import Carbon
import Cocoa
import Foundation
import WebKit

// MARK: - Floating Window

class MarketPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

class DragBarView: NSView {
    var isLocked: Bool = false
    override func mouseDown(with event: NSEvent) {
        if !isLocked {
            window?.performDrag(with: event)
        }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate, NSWindowDelegate {
    private var panel: MarketPanel!
    private var headerBar: DragBarView!
    private var webView: WKWebView!
    private var statusDot: NSView!
    private var btcLabel: NSTextField!
    private var cybLabel: NSTextField!
    private var pinBtn: NSButton!
    private var lockBtn: NSButton!
    private var statusItem: NSStatusItem!
    private var hotKeyLeftRef: EventHotKeyRef?
    private var hotKeyRightRef: EventHotKeyRef?
    private var hotKeyEnabled = true

    private var isPinned = true
    private var isLocked = false
    private var isHiddenByUser = false
    private var isWebLoaded = false
    private var forceShowAShare = false
    private var ashareVisible = true
    private var showCrypto = false

    private let ashareEngine = AShareEngine()
    private let binanceEngine = BinanceEngine()

    private var lastAShareJSON: String?
    private var lastCryptoJSON: String?
    private var cryptoTimer: Timer?
    private var ashareTimer: Timer?
    private var ashareTickCount = 0
    private var bannerResetWork: DispatchWorkItem?
    private var activityToken: NSObjectProtocol?

    private let frameKey = "UnifiedMarketWindowFrameV10"

    func applicationDidFinishLaunching(_ notification: Notification) {
        activityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Unified A-Share & Binance live monitor"
        )
        setupStatusItem()
        setupGlobalHotKey()
        setupWindow()
        wireEngines()

        // 监听系统休眠唤醒，自动重建网络连接并恢复刷新
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        updateAShareVisibility(adjustHeight: false)
        if ashareVisible { ashareEngine.fetchQuotes() }
        binanceEngine.fetchActiveSymbols()
        binanceEngine.pollAllPrices()

        // 币安每 5 秒刷新
        let ct = Timer(timeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.binanceEngine.pollAllPrices()
        }
        RunLoop.main.add(ct, forMode: .common)
        cryptoTimer = ct

        // A 股交易时段 3 秒一刷，15:01 后自动隐藏并停止拉取
        let at = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.updateAShareVisibility(adjustHeight: true)
            guard self.ashareVisible else { return }
            self.ashareTickCount += 1
            if self.ashareEngine.isTradingTime() || self.ashareTickCount % 5 == 0 {
                self.ashareEngine.fetchQuotes()
            }
        }
        RunLoop.main.add(at, forMode: .common)
        ashareTimer = at
    }

    func applicationWillTerminate(_ notification: Notification) {
        binanceEngine.saveCacheSync()
    }

    private func wireEngines() {
        ashareEngine.onUpdate = { [weak self] payload, cyb in
            guard let self = self else { return }
            if let c = cyb {
                let sign = c.pct > 0 ? "+" : ""
                self.cybLabel.stringValue = String(format: "创%.0f %@%.2f%%", c.price, sign, c.pct)
                self.cybLabel.textColor = c.pct > 0
                    ? NSColor(calibratedRed: 0.86, green: 0.15, blue: 0.15, alpha: 1)
                    : (c.pct < 0 ? NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.24, alpha: 1) : NSColor(calibratedWhite: 0.4, alpha: 1))
            }
            guard let data = try? JSONEncoder().encode(payload),
                  let json = String(data: data, encoding: .utf8) else { return }
            self.lastAShareJSON = json
            if self.isWebLoaded {
                self.webView.evaluateJavaScript("window.__updateAshare && window.__updateAshare(\(json));", completionHandler: nil)
            }
        }

        binanceEngine.onUpdate = { [weak self] payload, btcPrice, btcChg5m in
            guard let self = self else { return }

            // 绿点脉冲
            self.statusDot.layer?.backgroundColor = NSColor(calibratedRed: 0.25, green: 0.85, blue: 0.45, alpha: 1).cgColor
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.statusDot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            }

            // 更新顶部常驻 BTC 实时价格
            if let p = btcPrice {
                let nf = NumberFormatter()
                nf.numberStyle = .decimal
                nf.maximumFractionDigits = 0
                let priceStr = nf.string(from: NSNumber(value: p)) ?? String(format: "%.0f", p)
                self.btcLabel.stringValue = "BTC $\(priceStr)"
                if let c = btcChg5m {
                    self.btcLabel.textColor = c >= 0
                        ? NSColor(calibratedRed: 0.08, green: 0.50, blue: 0.24, alpha: 1)
                        : NSColor(calibratedRed: 0.86, green: 0.15, blue: 0.15, alpha: 1)
                }
            }

            if let data = try? JSONEncoder().encode(payload),
               let json = String(data: data, encoding: .utf8) {
                self.lastCryptoJSON = json
                if self.isWebLoaded {
                    self.webView.evaluateJavaScript("window.__orionUpdate && window.__orionUpdate(\(json));", completionHandler: nil)
                }
            }
        }

        binanceEngine.onError = { [weak self] msg in
            self?.statusDot.layer?.backgroundColor = NSColor.systemRed.cgColor
            let safe = msg.replacingOccurrences(of: "'", with: "\\'")
            self?.webView.evaluateJavaScript("document.getElementById('statusText').textContent='重连: \(safe)';", completionHandler: nil)
        }

        binanceEngine.onAlert = { [weak self] sym, pct, base, cur, extraCount in
            self?.fireAlert(sym: sym, pct: pct, base: base, cur: cur, extraCount: extraCount)
        }
    }

    private func setupWindow() {
        ashareVisible = !showCrypto || forceShowAShare || ashareEngine.isAShareActiveHours()
        let width: CGFloat = 278
        let height: CGFloat = showCrypto ? (ashareVisible ? 336 : 226) : 168
        let headerH: CGFloat = 26

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let screen = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var rect = NSRect(x: screen.maxX - width - 12, y: screen.minY + 12, width: width, height: height)
        if let savedStr = UserDefaults.standard.string(forKey: frameKey) {
            let saved = NSRectFromString(savedStr)
            if saved.width >= 150 && saved.height >= 180 { rect = saved }
        }

        panel = MarketPanel(
            contentRect: rect,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.delegate = self
        panel.hidesOnDeactivate = false
        panel.minSize = NSSize(width: 150, height: 180)
        panel.isOpaque = false
        panel.backgroundColor = NSColor(calibratedWhite: 0.99, alpha: 0.98)
        panel.level = .floating
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSView(frame: NSRect(x: 0, y: 0, width: rect.width, height: rect.height))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.white.cgColor
        root.layer?.cornerRadius = 10
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1.0
        root.layer?.borderColor = NSColor(calibratedWhite: 0.85, alpha: 1.0).cgColor

        headerBar = DragBarView(frame: NSRect(x: 0, y: rect.height - headerH, width: rect.width, height: headerH))
        headerBar.autoresizingMask = [.width, .minYMargin]
        headerBar.wantsLayer = true
        headerBar.layer?.backgroundColor = NSColor(calibratedWhite: 0.97, alpha: 1.0).cgColor

        let divider = NSView(frame: NSRect(x: 0, y: 0, width: rect.width, height: 1))
        divider.autoresizingMask = [.width]
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(calibratedWhite: 0.89, alpha: 1.0).cgColor
        headerBar.addSubview(divider)

        statusDot = NSView(frame: NSRect(x: 8, y: 10, width: 6, height: 6))
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 3.0
        statusDot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        headerBar.addSubview(statusDot)

        btcLabel = NSTextField(labelWithString: "BTC ...")
        btcLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .bold)
        btcLabel.textColor = NSColor(calibratedWhite: 0.12, alpha: 1)
        btcLabel.frame = NSRect(x: 18, y: 4, width: 98, height: 18)
        headerBar.addSubview(btcLabel)

        cybLabel = NSTextField(labelWithString: "创 ...")
        cybLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .bold)
        cybLabel.textColor = NSColor(calibratedWhite: 0.30, alpha: 1)
        cybLabel.frame = NSRect(x: 118, y: 4, width: 106, height: 18)
        headerBar.addSubview(cybLabel)

        let closeBtn = makeBtn("×", x: rect.width - 18, action: #selector(closeApp), size: 12)
        let hideBtn = makeBtn("−", x: rect.width - 34, action: #selector(toggleVisibility), size: 12)
        let reloadBtn = makeBtn("↻", x: rect.width - 50, action: #selector(manualRefresh), size: 11)
        pinBtn = makeBtn("📌", x: -100, action: #selector(togglePin), size: 8)
        lockBtn = makeBtn("🔓", x: -100, action: #selector(toggleLock), size: 8)
        for b in [closeBtn, hideBtn, reloadBtn] {
            b.autoresizingMask = [.minXMargin]
            headerBar.addSubview(b)
        }

        let ucc = WKUserContentController()
        let handlers = ["searchStock", "addStock", "removeStock", "requestMinuteChart",
                        "setAlertMode", "setThreshold", "testAlert", "openSymbol"]
        for h in handlers { ucc.add(self, name: h) }

        let cfg = WKWebViewConfiguration()
        cfg.userContentController = ucc

        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: rect.width, height: rect.height - headerH), configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        webView.navigationDelegate = self
        webView.setValue(false, forKey: "drawsBackground")
        webView.pageZoom = 0.86

        let htmlURL = Bundle.main.url(forResource: "ui", withExtension: "html")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("ui.html")
        webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())

        root.addSubview(webView)
        root.addSubview(headerBar)
        panel.contentView = root
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            if self?.isHiddenByUser == false {
                self?.panel.orderFrontRegardless()
            }
        }
    }

    private func makeBtn(_ title: String, x: CGFloat, action: Selector, size: CGFloat) -> NSButton {
        let b = NSButton(frame: NSRect(x: x, y: 3, width: 16, height: 19))
        b.title = title
        b.isBordered = false
        b.font = NSFont.systemFont(ofSize: size, weight: .medium)
        b.contentTintColor = NSColor(calibratedWhite: 0.35, alpha: 1)
        b.target = self
        b.action = action
        return b
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isWebLoaded = true
        webView.evaluateJavaScript("window.__setAShareVisible && window.__setAShareVisible(\(ashareVisible ? "true" : "false"));", completionHandler: nil)
        webView.evaluateJavaScript("window.__setCryptoVisible && window.__setCryptoVisible(\(showCrypto ? "true" : "false"));", completionHandler: nil)
        if let a = lastAShareJSON {
            webView.evaluateJavaScript("window.__updateAshare && window.__updateAshare(\(a));", completionHandler: nil)
        }
        if let c = lastCryptoJSON {
            webView.evaluateJavaScript("window.__orionUpdate && window.__orionUpdate(\(c));", completionHandler: nil)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isWebLoaded = false
        let htmlURL = Bundle.main.url(forResource: "ui", withExtension: "html")
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("ui.html")
        webView.loadFileURL(htmlURL, allowingReadAccessTo: htmlURL.deletingLastPathComponent())
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        switch message.name {
        case "searchStock":
            if let q = message.body as? String {
                ashareEngine.searchStocks(query: q) { [weak self] items in
                    if let d = try? JSONEncoder().encode(items), let js = String(data: d, encoding: .utf8) {
                        self?.webView.evaluateJavaScript("window.__renderStockSearch && window.__renderStockSearch(\(js));", completionHandler: nil)
                    }
                }
            }
        case "addStock":
            if let code = message.body as? String { ashareEngine.addStock(code) }
        case "removeStock":
            if let code = message.body as? String { ashareEngine.removeStock(code) }
        case "requestMinuteChart":
            if let code = message.body as? String {
                ashareEngine.fetchMinuteChart(code: code) { [weak self] payload in
                    if let d = try? JSONEncoder().encode(payload), let js = String(data: d, encoding: .utf8) {
                        self?.webView.evaluateJavaScript("window.__updateMinuteChart && window.__updateMinuteChart(\(js));", completionHandler: nil)
                    }
                }
            }
        case "setAlertMode":
            if let mode = message.body as? String { binanceEngine.alertMode = mode }
        case "setThreshold":
            if let val = message.body as? Double, val > 0 { binanceEngine.thresholdRatio = val / 100.0 }
        case "testAlert":
            fireAlert(sym: "CKBUSDT", pct: binanceEngine.thresholdRatio * 100.0 + 0.15, base: 0.001500, cur: 0.001547, extraCount: 0)
        case "openSymbol":
            if let sym = message.body as? String,
               let url = URL(string: "https://www.binance.com/en/futures/\(sym)") {
                NSWorkspace.shared.open(url)
            }
        default:
            break
        }
    }

    // MARK: - Actions, Menu Bar & Boss Key (Option + B)

    private func updateAShareVisibility(adjustHeight: Bool) {
        let shouldShow = !showCrypto || forceShowAShare || ashareEngine.isAShareActiveHours()
        cybLabel.isHidden = !shouldShow
        guard shouldShow != ashareVisible else { return }
        ashareVisible = shouldShow

        if isWebLoaded {
            webView.evaluateJavaScript("window.__setAShareVisible && window.__setAShareVisible(\(shouldShow ? "true" : "false"));", completionHandler: nil)
        }

        if adjustHeight {
            let delta: CGFloat = 110
            var f = panel.frame
            if shouldShow {
                f.size.height = max(280, f.size.height + delta)
            } else {
                f.size.height = max(168, f.size.height - delta)
            }
            panel.setFrame(f, display: true, animate: false)
            saveFrame()
        }

        if shouldShow {
            ashareEngine.fetchQuotes()
        }
    }

    @objc private func toggleCryptoVisible() {
        showCrypto.toggle()
        if isWebLoaded {
            webView.evaluateJavaScript("window.__setCryptoVisible && window.__setCryptoVisible(\(showCrypto ? "true" : "false"));", completionHandler: nil)
        }
        var f = panel.frame
        if showCrypto {
            f.size.height = ashareVisible ? 336 : 226
            binanceEngine.pollAllPrices()
        } else {
            f.size.height = 168
        }
        panel.setFrame(f, display: true, animate: false)
        saveFrame()
        updateAShareVisibility(adjustHeight: false)
    }

    @objc private func toggleForceAShare() {
        forceShowAShare.toggle()
        updateAShareVisibility(adjustHeight: true)
    }

    @objc private func handleSystemWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self = self else { return }
            self.updateAShareVisibility(adjustHeight: true)
            self.ashareEngine.resetSession()
            self.binanceEngine.resetSession()
            if self.ashareVisible { self.ashareEngine.fetchQuotes() }
            self.binanceEngine.pollAllPrices()
            if !self.isHiddenByUser {
                self.panel.orderFrontRegardless()
            }
        }
    }

    @objc private func manualRefresh() {
        updateAShareVisibility(adjustHeight: true)
        ashareEngine.resetSession()
        binanceEngine.resetSession()
        if ashareVisible { ashareEngine.fetchQuotes() }
        binanceEngine.pollAllPrices()
    }
    @objc private func closeApp() { NSApp.terminate(nil) }

    @objc private func togglePin() {
        isPinned.toggle()
        panel.level = isPinned ? .floating : .normal
        pinBtn.alphaValue = isPinned ? 1.0 : 0.35
    }

    @objc private func toggleLock() {
        isLocked.toggle()
        headerBar.isLocked = isLocked
        lockBtn.title = isLocked ? "🔒" : "🔓"
        if isLocked { panel.styleMask.remove(.resizable) } else { panel.styleMask.insert(.resizable) }
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
    private func saveFrame() {
        UserDefaults.standard.set(NSStringFromRect(panel.frame), forKey: frameKey)
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            btn.title = "●"
            btn.font = NSFont.systemFont(ofSize: 9)
            btn.toolTip = "行情监控（左键显示/隐藏，右键菜单，老板键 ← / →）"
            btn.action = #selector(statusItemClicked(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
            btn.target = self
        }
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if let ev = NSApp.currentEvent, ev.type == .rightMouseUp {
            let menu = NSMenu()
            let t1 = NSMenuItem(title: isHiddenByUser ? "显示窗口 (← / →)" : "隐藏窗口 (← / →)", action: #selector(toggleVisibility), keyEquivalent: "")
            t1.target = self; menu.addItem(t1)
            let tHK = NSMenuItem(title: hotKeyEnabled ? "暂停 ←/→ 老板键" : "启用 ←/→ 老板键", action: #selector(toggleHotKeyEnabled), keyEquivalent: "")
            tHK.target = self; menu.addItem(tHK)
            let tAS = NSMenuItem(title: forceShowAShare ? "A股区: 恢复自动(15:05关)" : "A股区: 强制显示", action: #selector(toggleForceAShare), keyEquivalent: "")
            tAS.target = self; menu.addItem(tAS)
            let tCR = NSMenuItem(title: showCrypto ? "币圈区: 关闭" : "币圈区: 显示", action: #selector(toggleCryptoVisible), keyEquivalent: "")
            tCR.target = self; menu.addItem(tCR)
            let t2 = NSMenuItem(title: binanceEngine.alertMode == "off" ? "开启异动提醒" : "静音异动提醒", action: #selector(toggleMute), keyEquivalent: "")
            t2.target = self; menu.addItem(t2)
            let tLock = NSMenuItem(title: isLocked ? "解锁窗口位置" : "锁定窗口位置", action: #selector(toggleLock), keyEquivalent: "")
            tLock.target = self; menu.addItem(tLock)
            let tPin = NSMenuItem(title: isPinned ? "取消置顶" : "窗口置顶", action: #selector(togglePin), keyEquivalent: "")
            tPin.target = self; menu.addItem(tPin)
            let tReset = NSMenuItem(title: "移回右下角", action: #selector(resetPosition), keyEquivalent: "")
            tReset.target = self; menu.addItem(tReset)
            menu.addItem(NSMenuItem.separator())
            let t3 = NSMenuItem(title: "退出监控", action: #selector(closeApp), keyEquivalent: "")
            t3.target = self; menu.addItem(t3)
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else {
            toggleVisibility()
        }
    }

    @objc private func toggleVisibility() {
        isHiddenByUser.toggle()
        if isHiddenByUser {
            panel.orderOut(nil)
            statusItem.button?.alphaValue = 0.35
        } else {
            panel.orderFrontRegardless()
            statusItem.button?.alphaValue = 1.0
        }
    }

    @objc private func toggleMute() {
        binanceEngine.alertMode = (binanceEngine.alertMode == "off") ? "all" : "off"
    }

    @objc private func resetPosition() {
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main ?? NSScreen.screens.first
        let screen = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let rect = NSRect(x: screen.maxX - 278 - 12, y: screen.minY + 12, width: 278, height: 336)
        panel.setFrame(rect, display: true)
        isHiddenByUser = false
        panel.orderFrontRegardless()
        statusItem.button?.alphaValue = 1.0
        saveFrame()
    }

    private func setupGlobalHotKey() {
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, userData -> OSStatus in
            guard let p = userData else { return noErr }
            let del = Unmanaged<AppDelegate>.fromOpaque(p).takeUnretainedValue()
            DispatchQueue.main.async { del.toggleVisibility() }
            return noErr
        }, 1, &eventSpec, ptr, nil)
        registerArrowHotKeys()
    }

    private func registerArrowHotKeys() {
        let hotKeyLeftID = EventHotKeyID(signature: OSType(0x4D4B5431), id: 1)  // 'MKT1'
        let hotKeyRightID = EventHotKeyID(signature: OSType(0x4D4B5431), id: 2)
        RegisterEventHotKey(UInt32(kVK_LeftArrow), 0, hotKeyLeftID, GetApplicationEventTarget(), 0, &hotKeyLeftRef)
        RegisterEventHotKey(UInt32(kVK_RightArrow), 0, hotKeyRightID, GetApplicationEventTarget(), 0, &hotKeyRightRef)
    }

    private func unregisterArrowHotKeys() {
        if let ref = hotKeyLeftRef { UnregisterEventHotKey(ref); hotKeyLeftRef = nil }
        if let ref = hotKeyRightRef { UnregisterEventHotKey(ref); hotKeyRightRef = nil }
    }

    @objc private func toggleHotKeyEnabled() {
        hotKeyEnabled.toggle()
        if hotKeyEnabled { registerArrowHotKeys() } else { unregisterArrowHotKeys() }
    }

    private func fireAlert(sym: String, pct: Double, base: Double, cur: Double, extraCount: Int) {
        NSSound(named: NSSound.Name("Glass"))?.play()
        let baseName = sym.replacingOccurrences(of: "USDT", with: "")
        let extra = extraCount > 0 ? " (+\(extraCount)币)" : ""
        let banner = String(format: "🚀 %@ 10s +%.2f%%%@", baseName, pct, extra).replacingOccurrences(of: "'", with: "\\'")
        webView.evaluateJavaScript("window.__orionAlert && window.__orionAlert('\(banner)');", completionHandler: nil)

        bannerResetWork?.cancel()
        let reset = DispatchWorkItem { [weak self] in
            self?.webView.evaluateJavaScript("window.__orionAlert && window.__orionAlert('');", completionHandler: nil)
        }
        bannerResetWork = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: reset)

        let title = String(format: "🚀 %@ 10s 急涨 +%.2f%%", baseName, pct)
        let msg = String(format: "%@ 10秒内上涨 +%.2f%% (%.6f -> %.6f)%@", sym, pct, base, cur, extra)
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = ["-e", "display notification \"\(msg)\" with title \"\(title)\" sound name \"Glass\""]
        try? task.run()
    }
}

// MARK: - Main

@main
struct MarketMonitorEntry {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
