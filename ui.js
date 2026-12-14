(() => {
  function postNative(name, value) {
    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name]) {
      window.webkit.messageHandlers[name].postMessage(value);
    }
  }
  window.postNative = postNative;

  // ---------------- A 股区域 ----------------
  const ashareSec = document.querySelector('.ashare-sec');
  const cryptoSec = document.querySelector('.crypto-sec');
  const ashareTitle = document.getElementById('ashareTitle');

  window.__setAShareVisible = (visible) => {
    if (ashareSec) {
      ashareSec.style.display = visible ? 'flex' : 'none';
    }
  };

  window.__setCryptoVisible = (visible) => {
    if (cryptoSec) {
      cryptoSec.style.display = visible ? 'flex' : 'none';
    }
  };
  const ashareStatus = document.getElementById('ashareStatus');
  const ashareGrid = document.getElementById('ashareGrid');
  const addStockBtn = document.getElementById('addStockBtn');
  const chartToggleBtn = document.getElementById('chartToggleBtn');
  const ashareSearchBox = document.getElementById('ashareSearchBox');
  const ashareSearchInput = document.getElementById('ashareSearchInput');
  const ashareSearchResults = document.getElementById('ashareSearchResults');
  const miniChart = document.getElementById('miniChart');
  const chartTitle = document.getElementById('chartTitle');
  const chartRange = document.getElementById('chartRange');
  const chartSvg = document.getElementById('chartSvg');

  let selectedStockCode = null;
  let showChart = false;
  let searchTimer = null;

  addStockBtn.addEventListener('click', () => {
    ashareSearchBox.classList.toggle('show');
    if (ashareSearchBox.classList.contains('show')) {
      ashareSearchInput.focus();
    } else {
      ashareSearchInput.value = '';
      ashareSearchResults.style.display = 'none';
    }
  });

  chartToggleBtn.addEventListener('click', () => {
    showChart = !showChart;
    miniChart.classList.toggle('show', showChart);
    chartToggleBtn.classList.toggle('active', showChart);
    if (showChart && selectedStockCode) {
      postNative('requestMinuteChart', selectedStockCode);
    }
  });

  ashareSearchInput.addEventListener('input', () => {
    clearTimeout(searchTimer);
    const q = ashareSearchInput.value.trim();
    if (!q) {
      ashareSearchResults.style.display = 'none';
      return;
    }
    searchTimer = setTimeout(() => postNative('searchStock', q), 220);
  });

  window.__renderStockSearch = (items) => {
    if (!items || !items.length) {
      ashareSearchResults.innerHTML = '<div style="padding:6px;color:#9ca3af;font-size:10.5px;">无匹配 A 股</div>';
      ashareSearchResults.style.display = 'block';
      return;
    }
    ashareSearchResults.innerHTML = items.map(it =>
      `<div class="s-item" onclick="window.__pickStock('${it.code}')">
        <span><b>${it.name}</b> <span style="color:#6b7280;font-size:10px;">${it.code}</span></span>
        <span style="color:#2563eb;font-size:10px;">+ 添加</span>
      </div>`
    ).join('');
    ashareSearchResults.style.display = 'block';
  };

  window.__pickStock = (code) => {
    postNative('addStock', code);
    ashareSearchInput.value = '';
    ashareSearchResults.style.display = 'none';
    ashareSearchBox.classList.remove('show');
  };

  window.__delStock = (code, ev) => {
    if (ev) ev.stopPropagation();
    postNative('removeStock', code);
  };

  window.__selectStock = (code) => {
    selectedStockCode = code;
    if (showChart) postNative('requestMinuteChart', code);
    if (window.__lastAsharePayload) window.__updateAshare(window.__lastAsharePayload);
  };

  window.__updateAshare = (payload) => {
    window.__lastAsharePayload = payload;
    const list = payload.stocks || [];
    if (!selectedStockCode && list.length > 0) selectedStockCode = list[0].code;

    ashareTitle.textContent = `自选 (${list.length}/10)`;

    if (!list.length) {
      ashareGrid.innerHTML = '<div style="grid-column:1/3;padding:10px;color:#9ca3af;text-align:center;">点右上角 ＋ 添加自选股</div>';
      return;
    }

    ashareGrid.innerHTML = list.map(st => {
      const cls = st.pct > 0 ? 'a-up' : (st.pct < 0 ? 'a-down' : 'a-flat');
      const sign = st.pct > 0 ? '+' : '';
      const sel = st.code === selectedStockCode ? ' selected' : '';
      return `<div class="a-cell${sel}" onclick="window.__selectStock('${st.code}')">
        <div class="a-name-wrap">
          <span class="a-del" onclick="window.__delStock('${st.code}', event)" title="移除">✕</span>
          <span class="a-name">${st.name}</span>
        </div>
        <div class="a-right">
          <div class="a-price ${cls}">${st.price.toFixed(2)}</div>
          <div class="a-pct ${cls}">${sign}${st.pct.toFixed(2)}%</div>
        </div>
      </div>`;
    }).join('');
  };

  window.__updateMinuteChart = (data) => {
    if (!showChart) return;
    const pts = data.prices || [];
    chartTitle.textContent = `${data.name || data.code} 分时`;
    if (pts.length < 2) {
      chartRange.textContent = '暂无分时';
      chartSvg.innerHTML = '';
      return;
    }
    const prev = data.prevClose || pts[0];
    const minV = Math.min(...pts, prev);
    const maxV = Math.max(...pts, prev);
    const span = Math.max(maxV - minV, 0.001);
    chartRange.textContent = `高 ${maxV.toFixed(2)} 低 ${minV.toFixed(2)}`;

    const w = 260, h = 44, pad = 3;
    const coords = pts.map((v, i) => {
      const x = (i / Math.max(pts.length - 1, 1)) * w;
      const y = pad + (1 - (v - minV) / span) * (h - pad * 2);
      return `${x.toFixed(1)},${y.toFixed(1)}`;
    }).join(' ');
    const baseY = (pad + (1 - (prev - minV) / span) * (h - pad * 2)).toFixed(1);
    const color = pts[pts.length - 1] >= prev ? '#dc2626' : '#15803d';

    chartSvg.innerHTML = `
      <line x1="0" y1="${baseY}" x2="${w}" y2="${baseY}" stroke="#d1d5db" stroke-dasharray="2,2" stroke-width="1"/>
      <polyline fill="none" stroke="${color}" stroke-width="1.4" points="${coords}"/>
    `;
  };

  // ---------------- 币安 5m 区域 ----------------
  let lastCrypto = null;
  let prevChg = {};
  let alertMode = 'all';
  let threshValues = [3.0, 2.0, 5.0];
  let threshIdx = 0;

  let pinnedSymbols = [];
  try {
    const saved = localStorage.getItem('orion_pinned_symbols');
    pinnedSymbols = saved ? JSON.parse(saved) : ['CKBUSDT'];
  } catch (e) { pinnedSymbols = ['CKBUSDT']; }

  const cryptoSearch = document.getElementById('cryptoSearch');
  const alertModeBtn = document.getElementById('alertModeBtn');
  const threshBtn = document.getElementById('threshBtn');
  const testBtn = document.getElementById('testBtn');
  const alertBar = document.getElementById('alertBar');
  const pinnedWrap = document.getElementById('pinnedWrap');
  const pinnedListEl = document.getElementById('pinnedList');
  const gainersEl = document.getElementById('gainers');
  const losersEl = document.getElementById('losers');
  const statusText = document.getElementById('statusText');
  const updatedText = document.getElementById('updatedText');

  window.togglePinSymbol = (sym, ev) => {
    if (ev) ev.stopPropagation();
    const idx = pinnedSymbols.indexOf(sym);
    if (idx >= 0) pinnedSymbols.splice(idx, 1);
    else pinnedSymbols.push(sym);
    try { localStorage.setItem('orion_pinned_symbols', JSON.stringify(pinnedSymbols)); } catch (e) {}
    if (lastCrypto) renderCrypto(lastCrypto, false);
  };

  cryptoSearch.addEventListener('input', () => { if (lastCrypto) renderCrypto(lastCrypto, false); });
  alertModeBtn.addEventListener('click', () => {
    alertMode = alertMode === 'all' ? 'ckb' : (alertMode === 'ckb' ? 'off' : 'all');
    alertModeBtn.textContent = alertMode === 'all' ? '全部' : (alertMode === 'ckb' ? '仅CKB' : '静音');
    alertModeBtn.classList.toggle('active', alertMode !== 'off');
    postNative('setAlertMode', alertMode);
  });
  threshBtn.addEventListener('click', () => {
    threshIdx = (threshIdx + 1) % threshValues.length;
    const val = threshValues[threshIdx];
    threshBtn.textContent = `+${val}%`;
    postNative('setThreshold', val);
  });
  testBtn.addEventListener('click', () => postNative('testAlert', '1'));

  function makeCryptoRow(it, animate) {
    const isUp = it.chg5m >= 0;
    const isPinned = pinnedSymbols.includes(it.s);
    let cls = 'row';
    if (it.alerted) cls += ' flash';
    else if (animate && prevChg[it.s] !== undefined) {
      if (it.chg5m > prevChg[it.s] + 0.01) cls += ' tick-up';
      else if (it.chg5m < prevChg[it.s] - 0.01) cls += ' tick-down';
    }
    const base = it.s.replace(/USDT$/, '');
    return `<div class="${cls}">
      <div class="left">
        <span class="star ${isPinned ? 'on' : ''}" onclick="togglePinSymbol('${it.s}', event)">${isPinned ? '★' : '☆'}</span>
        <span class="sym" onclick="postNative('openSymbol','${it.s}')">${base}</span>
      </div>
      <span class="pct ${isUp ? 'up' : 'down'}">${isUp ? '+' : ''}${it.chg5m.toFixed(2)}%</span>
    </div>`;
  }

  function renderCrypto(payload, animate = true) {
    lastCrypto = payload;
    const q = (cryptoSearch.value || '').trim().toUpperCase();
    const all = payload.items || [];
    const bySym = {};
    for (const it of all) bySym[it.s] = it;

    const pinned = pinnedSymbols.map(s => bySym[s]).filter(Boolean);
    if (pinned.length > 0 && !q) {
      pinnedWrap.classList.add('show');
      pinnedListEl.innerHTML = pinned.map(it => makeCryptoRow(it, animate)).join('');
    } else {
      pinnedWrap.classList.remove('show');
    }

    const list = q ? all.filter(it => it.s.includes(q)) : all;
    const gainers = list.filter(it => it.chg5m >= 0).sort((a, b) => b.chg5m - a.chg5m).slice(0, q ? 80 : 60);
    const losers = list.filter(it => it.chg5m < 0).sort((a, b) => a.chg5m - b.chg5m).slice(0, q ? 80 : 60);

    const gS = gainersEl.scrollTop, lS = losersEl.scrollTop;
    gainersEl.innerHTML = gainers.length ? gainers.map(it => makeCryptoRow(it, animate)).join('') : '<div style="padding:8px;color:#9ca3af;">暂无</div>';
    losersEl.innerHTML = losers.length ? losers.map(it => makeCryptoRow(it, animate)).join('') : '<div style="padding:8px;color:#9ca3af;">暂无</div>';
    gainersEl.scrollTop = gS;
    losersEl.scrollTop = lS;

    if (animate) {
      const next = {};
      for (const it of all) next[it.s] = it.chg5m;
      prevChg = next;
    }
    statusText.textContent = `Binance ${payload.total} 币 · ${payload.winSec}s`;
    updatedText.textContent = payload.updatedAt;
  }

  window.__orionUpdate = (p) => renderCrypto(p, true);
  window.__orionAlert = (text) => {
    if (!text) { alertBar.classList.remove('show'); return; }
    alertBar.textContent = text;
    alertBar.classList.add('show');
  };
})();
