import Foundation

// MARK: - Shared Models

struct AStockQuote: Encodable {
    let code: String
    let name: String
    let price: Double
    let prevClose: Double
    let pct: Double
}

struct ASharePayload: Encodable {
    let marketState: String
    let updatedAt: String
    let stocks: [AStockQuote]
}

struct StockSearchItem: Encodable {
    let code: String
    let name: String
}

struct MinuteChartPayload: Encodable {
    let code: String
    let name: String
    let prevClose: Double
    let prices: [Double]
}

struct BinancePriceItem: Decodable {
    let symbol: String
    let price: String
}

struct Binance24hrItem: Decodable {
    let symbol: String
    let quoteVolume: String
    let count: Int?
}

struct HistPoint: Codable {
    let ts: TimeInterval
    let price: Double
}

struct CryptoUIItem: Encodable {
    let s: String
    let p: Double
    let chg5m: Double
    let alerted: Bool
}

struct CryptoPayload: Encodable {
    let total: Int
    let winSec: Int
    let updatedAt: String
    let items: [CryptoUIItem]
}

// MARK: - A-Share Engine (Tencent Quote + Sina Search + Tencent Minute)

class AShareEngine {
    private let watchlistKey = "UnifiedAShareWatchlist"
    private var watchlist: [String] = []
    private var lastNames: [String: String] = [:]
    private var isFetching = false
    private var fetchStartTs: TimeInterval = 0

    private var session: URLSession = AShareEngine.makeSession()

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 8.0
        cfg.timeoutIntervalForResource = 10.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: cfg)
    }

    func resetSession() {
        session.invalidateAndCancel()
        session = AShareEngine.makeSession()
        isFetching = false
        fetchStartTs = 0
    }

    var onUpdate: ((ASharePayload, AStockQuote?) -> Void)?

    init() {
        loadWatchlist()
    }

    private func loadWatchlist() {
        if let saved = UserDefaults.standard.stringArray(forKey: watchlistKey), !saved.isEmpty {
            watchlist = saved
        } else if let legacy = UserDefaults(suiteName: "local.hitgen.hud")?.stringArray(forKey: "watchlist"), !legacy.isEmpty {
            watchlist = Array(legacy.prefix(10))
            saveWatchlist()
        } else {
            watchlist = ["sh688222"] // 默认成都先导
            saveWatchlist()
        }
    }

    private func saveWatchlist() {
        UserDefaults.standard.set(watchlist, forKey: watchlistKey)
    }

    func addStock(_ code: String) {
        let c = code.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, !watchlist.contains(c), watchlist.count < 10 else { return }
        watchlist.append(c)
        saveWatchlist()
        fetchQuotes()
    }

    func removeStock(_ code: String) {
        watchlist.removeAll { $0.lowercased() == code.lowercased() }
        saveWatchlist()
        fetchQuotes()
    }

    func isTradingTime() -> Bool {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let comps = cal.dateComponents([.weekday, .hour, .minute], from: now)
        guard let wd = comps.weekday, wd >= 2 && wd <= 6,
              let h = comps.hour, let m = comps.minute else { return false }
        let hm = h * 100 + m
        return (hm >= 915 && hm <= 1135) || (hm >= 1255 && hm <= 1501)
    }

    /// 盘中展示时段：工作日 09:15 ~ 15:01（15:01 后及周末自动隐藏 A 股区）
    func isAShareActiveHours() -> Bool {
        let cal = Calendar(identifier: .gregorian)
        let now = Date()
        let comps = cal.dateComponents([.weekday, .hour, .minute], from: now)
        guard let wd = comps.weekday, wd >= 2 && wd <= 6,
              let h = comps.hour, let m = comps.minute else { return false }
        let hm = h * 100 + m
        return hm >= 915 && hm <= 1501
    }

    func fetchQuotes() {
        let nowTs = Date().timeIntervalSince1970
        if isFetching {
            if (nowTs - fetchStartTs) > 12.0 {
                resetSession()
            } else {
                return
            }
        }
        if watchlist.isEmpty {
            let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
            onUpdate?(ASharePayload(marketState: "", updatedAt: df.string(from: Date()), stocks: []), nil)
            return
        }
        isFetching = true
        fetchStartTs = nowTs

        var reqCodes = watchlist
        if !reqCodes.contains("sz399006") { reqCodes.append("sz399006") }
        let codes = reqCodes.joined(separator: ",")
        guard let url = URL(string: "https://qt.gtimg.cn/q=\(codes)") else {
            isFetching = false
            return
        }

        var req = URLRequest(url: url)
        req.setValue("https://finance.qq.com", forHTTPHeaderField: "Referer")

        session.dataTask(with: req) { [weak self] data, _, _ in
            guard let self = self else { return }
            defer { DispatchQueue.main.async { self.isFetching = false } }
            guard let data = data else { return }

            let gbEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            let raw = String(data: data, encoding: String.Encoding(rawValue: gbEnc))
                ?? String(data: data, encoding: .utf8) ?? ""

            var map: [String: AStockQuote] = [:]
            for line in raw.components(separatedBy: ";") {
                guard let eqIdx = line.firstIndex(of: "="),
                      let qStart = line.firstIndex(of: "\""),
                      let qEnd = line.lastIndex(of: "\""), qEnd > qStart else { continue }
                let head = String(line[..<eqIdx])
                guard let underIdx = head.lastIndex(of: "_") else { continue }
                let code = String(head[head.index(after: underIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
                let body = String(line[line.index(after: qStart)..<qEnd])
                let parts = body.components(separatedBy: "~")
                guard parts.count > 32 else { continue }

                let name = parts[1]
                let price = Double(parts[3]) ?? 0
                let prevClose = Double(parts[4]) ?? 0
                let pct = Double(parts[32]) ?? (prevClose > 0 ? ((price - prevClose) / prevClose) * 100.0 : 0)
                let displayPrice = price > 0 ? price : prevClose
                map[code] = AStockQuote(code: code, name: name, price: displayPrice, prevClose: prevClose, pct: pct)
            }

            let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
            DispatchQueue.main.async {
                let ordered = self.watchlist.compactMap { map[$0] }
                let cyb = map["sz399006"]
                for q in ordered { self.lastNames[q.code] = q.name }
                let payload = ASharePayload(
                    marketState: "",
                    updatedAt: df.string(from: Date()),
                    stocks: ordered
                )
                self.onUpdate?(payload, cyb)
            }
        }.resume()
    }

    func searchStocks(query: String, completion: @escaping ([StockSearchItem]) -> Void) {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let url = URL(string: "https://suggest3.sinajs.cn/suggest/type=11,12,13,14,15&key=\(encoded)") else {
            completion([])
            return
        }
        var req = URLRequest(url: url)
        req.setValue("https://finance.sina.com.cn", forHTTPHeaderField: "Referer")

        session.dataTask(with: req) { data, _, _ in
            guard let data = data else { DispatchQueue.main.async { completion([]) }; return }
            let gbEnc = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            let raw = String(data: data, encoding: String.Encoding(rawValue: gbEnc))
                ?? String(data: data, encoding: .utf8) ?? ""

            guard let q1 = raw.firstIndex(of: "\""), let q2 = raw.lastIndex(of: "\""), q2 > q1 else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            let content = String(raw[raw.index(after: q1)..<q2])
            var results: [StockSearchItem] = []
            for row in content.components(separatedBy: ";") {
                let cols = row.components(separatedBy: ",")
                guard cols.count >= 5 else { continue }
                let code = cols[3].lowercased()
                let name = cols[4]
                if code.hasPrefix("sh") || code.hasPrefix("sz") || code.hasPrefix("bj") {
                    results.append(StockSearchItem(code: code, name: name))
                }
            }
            DispatchQueue.main.async { completion(Array(results.prefix(8))) }
        }.resume()
    }

    func fetchMinuteChart(code: String, completion: @escaping (MinuteChartPayload) -> Void) {
        guard let url = URL(string: "https://web.ifzq.gtimg.cn/appstock/app/minute/query?code=\(code)") else { return }
        session.dataTask(with: url) { [weak self] data, _, _ in
            guard let data = data,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let dataDict = root["data"] as? [String: Any],
                  let stockDict = dataDict[code] as? [String: Any],
                  let dataNode = stockDict["data"] as? [String: Any],
                  let lines = dataNode["data"] as? [String]
            else { return }

            var prices: [Double] = []
            for ln in lines {
                let parts = ln.components(separatedBy: " ")
                if parts.count >= 2, let p = Double(parts[1]), p > 0 {
                    prices.append(p)
                }
            }

            var prevClose: Double = prices.first ?? 0
            if let qt = stockDict["qt"] as? [String: Any],
               let arr = qt[code] as? [String], arr.count > 4,
               let pc = Double(arr[4]), pc > 0 {
                prevClose = pc
            }

            DispatchQueue.main.async {
                let name = self?.lastNames[code] ?? code
                completion(MinuteChartPayload(code: code, name: name, prevClose: prevClose, prices: prices))
            }
        }.resume()
    }
}

// MARK: - Binance Futures 5m Engine

class BinanceEngine {
    let changeWindowSec: TimeInterval = 300.0
    let alertWindowSec: TimeInterval = 10.0
    let cooldownSec: TimeInterval = 30.0
    var thresholdRatio: Double = 0.03
    var alertMode: String = "all"

    private var activeSymbols: Set<String> = []
    private var history: [String: [HistPoint]] = [:]
    private var lastAlertTs: [String: TimeInterval] = [:]
    private var recentAlerted: [String: TimeInterval] = [:]
    private var lastCacheSaveTs: TimeInterval = 0
    private var isPolling = false
    private var pollStartTs: TimeInterval = 0
    private var useVisionFallback = false
    private var activeSourceTag = ""
    private var lastFapiRetryTs: TimeInterval = 0

    private var cacheURL: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: "/tmp")
        return caches.appendingPathComponent("com.local.marketmonitor.cache.json")
    }

    private var session: URLSession = BinanceEngine.makeSession()

    private static func makeSession() -> URLSession {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 4.5
        cfg.timeoutIntervalForResource = 6.0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    func resetSession() {
        session.invalidateAndCancel()
        session = BinanceEngine.makeSession()
        isPolling = false
        pollStartTs = 0
    }

    var onUpdate: ((CryptoPayload, Double?, Double?) -> Void)?
    var onAlert: ((String, Double, Double, Double, Int) -> Void)?
    var onError: ((String) -> Void)?

    init() {
        loadCache()
    }

    func loadCache() {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: [HistPoint]].self, from: data) else { return }
        let now = Date().timeIntervalSince1970
        var pruned: [String: [HistPoint]] = [:]
        for (k, arr) in decoded {
            let valid = arr.filter { (now - $0.ts) <= (changeWindowSec + 6.0) }
            if !valid.isEmpty { pruned[k] = valid }
        }
        history = pruned
    }

    func saveCacheSync() {
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: cacheURL, options: .atomic)
        }
    }

    func fetchActiveSymbols() {
        let urlStr = useVisionFallback
            ? "https://data-api.binance.vision/api/v3/ticker/24hr"
            : "https://fapi.binance.com/fapi/v1/ticker/24hr"
        fetchActiveSymbolsFrom(urlStr: urlStr, allowFallback: !useVisionFallback)
    }

    private func fetchActiveSymbolsFrom(urlStr: String, allowFallback: Bool) {
        guard let url = URL(string: urlStr) else { return }
        session.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }
            if error != nil || data == nil {
                if allowFallback {
                    self.fetchActiveSymbolsFrom(urlStr: "https://data-api.binance.vision/api/v3/ticker/24hr", allowFallback: false)
                }
                return
            }
            guard let data = data,
                  let rows = try? JSONDecoder().decode([Binance24hrItem].self, from: data) else {
                if allowFallback {
                    self.fetchActiveSymbolsFrom(urlStr: "https://data-api.binance.vision/api/v3/ticker/24hr", allowFallback: false)
                }
                return
            }
            // 严格过滤低流动性/已下架僵尸币：24h 成交额 > 50 万 USDT 且成交笔数 > 200
            let set = Set(rows.filter {
                let vol = Double($0.quoteVolume) ?? 0
                let cnt = $0.count ?? 999
                return $0.symbol.hasSuffix("USDT") && !$0.symbol.contains("_") && vol >= 500_000 && cnt >= 200
            }.map { $0.symbol })
            DispatchQueue.main.async {
                if !set.isEmpty { self.activeSymbols = set }
            }
        }.resume()
    }

    func pollAllPrices() {
        let nowTs = Date().timeIntervalSince1970
        if isPolling {
            if (nowTs - pollStartTs) > 10.0 {
                resetSession()
            } else {
                return
            }
        }
        isPolling = true
        pollStartTs = nowTs

        // 若处于直连备用模式，每 60 秒尝试切回 fapi 合约源
        if useVisionFallback && (nowTs - lastFapiRetryTs) > 60.0 {
            useVisionFallback = false
            lastFapiRetryTs = nowTs
        }

        let primaryURL = useVisionFallback
            ? "https://data-api.binance.vision/api/v3/ticker/price"
            : "https://fapi.binance.com/fapi/v1/ticker/price"

        fetchPriceList(urlStr: primaryURL, allowFallback: !useVisionFallback)
    }

    private func fetchPriceList(urlStr: String, allowFallback: Bool) {
        guard let url = URL(string: urlStr) else {
            isPolling = false
            return
        }

        session.dataTask(with: url) { [weak self] data, _, error in
            guard let self = self else { return }

            if let error = error {
                if allowFallback {
                    DispatchQueue.main.async {
                        self.useVisionFallback = true
                        self.lastFapiRetryTs = Date().timeIntervalSince1970
                        self.fetchPriceList(urlStr: "https://data-api.binance.vision/api/v3/ticker/price", allowFallback: false)
                    }
                    return
                }
                DispatchQueue.main.async {
                    self.isPolling = false
                    self.onError?(error.localizedDescription)
                }
                return
            }

            guard let data = data,
                  let list = try? JSONDecoder().decode([BinancePriceItem].self, from: data) else {
                if allowFallback {
                    DispatchQueue.main.async {
                        self.useVisionFallback = true
                        self.lastFapiRetryTs = Date().timeIntervalSince1970
                        self.fetchPriceList(urlStr: "https://data-api.binance.vision/api/v3/ticker/price", allowFallback: false)
                    }
                    return
                }
                DispatchQueue.main.async { self.isPolling = false }
                return
            }

            let now = Date().timeIntervalSince1970
            let srcTag = urlStr.contains("vision") ? "vision" : "fapi"
            DispatchQueue.main.async {
                self.isPolling = false
                if !self.activeSourceTag.isEmpty && self.activeSourceTag != srcTag {
                    // 切换数据源（合约<->现货）时清空历史并重拉活跃列表，避免跨源价差导致假涨跌
                    self.history.removeAll()
                    self.activeSymbols.removeAll()
                    self.fetchActiveSymbols()
                }
                self.activeSourceTag = srcTag
                if self.activeSymbols.isEmpty {
                    self.fetchActiveSymbols()
                }
                self.processSnapshot(list, now: now)
            }
        }.resume()
    }

    private func processSnapshot(_ list: [BinancePriceItem], now: TimeInterval) {
        var uiItems: [CryptoUIItem] = []
        var triggered: [(sym: String, pct: Double, base: Double, cur: Double)] = []
        var maxSpan: TimeInterval = 5.0
        var btcPrice: Double? = nil
        var btcChg5m: Double? = nil

        for row in list {
            let sym = row.symbol
            guard sym.hasSuffix("USDT"), !sym.contains("_") else { continue }
            if !activeSymbols.isEmpty && !activeSymbols.contains(sym) && sym != "BTCUSDT" && sym != "CKBUSDT" { continue }
            guard let price = Double(row.price), price > 0 else { continue }

            var hist = history[sym] ?? []
            hist.removeAll { (now - $0.ts) > (changeWindowSec + 6.0) }
            // 过滤单步异常跳变（如脏价/下架归零）
            if let lastP = hist.last?.price, lastP > 0, abs(price - lastP) / lastP > 0.50 {
                hist.removeAll()
            }

            let recent10 = hist.filter { (now - $0.ts) <= (alertWindowSec + 2.5) }
            if let min10 = recent10.min(by: { $0.price < $1.price }), min10.price > 0 {
                let ratio10 = (price - min10.price) / min10.price
                let shouldCheck = (alertMode == "all") || (alertMode == "ckb" && sym == "CKBUSDT")
                if shouldCheck && ratio10 >= thresholdRatio {
                    let prev = lastAlertTs[sym] ?? 0
                    if (now - prev) >= cooldownSec {
                        lastAlertTs[sym] = now
                        recentAlerted[sym] = now
                        triggered.append((sym, ratio10 * 100.0, min10.price, price))
                    }
                }
            }

            let chg5m: Double
            if let oldest = hist.first, oldest.price > 0 {
                chg5m = ((price - oldest.price) / oldest.price) * 100.0
                maxSpan = max(maxSpan, now - oldest.ts)
            } else {
                chg5m = 0.0
            }

            hist.append(HistPoint(ts: now, price: price))
            history[sym] = hist

            if sym == "BTCUSDT" {
                btcPrice = price
                btcChg5m = chg5m
            }

            let flash = (recentAlerted[sym].map { (now - $0) < 15.0 }) ?? false
            uiItems.append(CryptoUIItem(s: sym, p: price, chg5m: chg5m, alerted: flash))
        }

        if (now - lastCacheSaveTs) >= 15.0 {
            lastCacheSaveTs = now
            let snap = history
            let target = cacheURL
            DispatchQueue.global(qos: .utility).async {
                if let d = try? JSONEncoder().encode(snap) { try? d.write(to: target, options: .atomic) }
            }
        }

        if let top = triggered.max(by: { $0.pct < $1.pct }) {
            onAlert?(top.sym, top.pct, top.base, top.cur, triggered.count - 1)
        }

        let df = DateFormatter(); df.dateFormat = "HH:mm:ss"
        let payload = CryptoPayload(
            total: uiItems.count,
            winSec: min(Int(changeWindowSec), Int(maxSpan)),
            updatedAt: df.string(from: Date()),
            items: uiItems
        )
        onUpdate?(payload, btcPrice, btcChg5m)
    }
}
