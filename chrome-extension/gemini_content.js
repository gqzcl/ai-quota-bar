(() => {
  let capturedPools = [];
  let capturedRpcRows = [];

  window.addEventListener('message', (event) => {
    if (event.source !== window || !event.data || event.data.source !== 'ai-quota-bar-interceptor') {
      return;
    }
    if (Array.isArray(event.data.pools) && event.data.pools.length > 0) {
      capturedPools = event.data.pools;
    }
    if (Array.isArray(event.data.rpcRows) && event.data.rpcRows.length > 0) {
      capturedRpcRows = event.data.rpcRows;
    }
    if (!synced && (capturedPools.length > 0 || capturedRpcRows.length > 0)) {
      const payload = extractPayload();
      if (hasQuotaContent(payload)) {
        synced = true;
        sendSync(payload);
      }
    }
  });

  function extractPayload() {
    const cards = [];
    try {
      const allEls = Array.from(document.querySelectorAll('section, article, li, div'));
      const seen = new Set();
      const titleMatchers = [
        /^(current\s+usage|当前用量|当前使用|5[\s\-]*hour\s+limit|5\s*小时)/i,
        /^(weekly\s+limit|每周限额|每周用量|周限额)/i
      ];

      for (const el of allEls) {
        const text = (el.innerText || '').trim();
        if (!text || text.length > 260) continue;
        if (!titleMatchers.some((r) => r.test(text))) continue;
        const pctMatch = text.match(/(\d{1,3}(?:\.\d+)?)\s*%\s*(used|remaining|left|已用|已使用|剩余|可用)/i);
        if (!pctMatch) continue;
        const firstLine = text.split(/\r?\n/)[0].trim();
        const key = firstLine.toLowerCase();
        if (seen.has(key)) continue;
        seen.add(key);
        const resetMatch = text.match(/(?:Resets[^\r\n]{1,60}|[^\r\n]{0,20}重置[^\r\n]{0,20})/i);
        const isRem = /remaining|left|剩余|可用/i.test(pctMatch[2]);
        cards.push({
          title: firstLine,
          percentUsed: isRem ? null : parseFloat(pctMatch[1]),
          percentRemaining: isRem ? parseFloat(pctMatch[1]) : null,
          resetText: resetMatch ? resetMatch[0].trim() : ''
        });
      }
    } catch (_) {}

    const progressbars = [];
    try {
      const els = document.querySelectorAll('[role="progressbar"]');
      for (const el of els) {
        const vn = parseFloat(el.getAttribute('aria-valuenow'));
        if (Number.isNaN(vn)) continue;
        const vm = parseFloat(el.getAttribute('aria-valuemax'));
        const label = el.getAttribute('aria-label') || '';
        const container = el.closest('section, article, li, tr, div') || el.parentElement;
        const parentText = container && container.innerText ? container.innerText.slice(0, 220) : '';
        progressbars.push({
          valueNow: vn,
          valueMax: !Number.isNaN(vm) && vm > 0 ? vm : 100,
          label: label,
          contextText: parentText
        });
      }
    } catch (_) {}

    let email = null;
    try {
      const acct = document.querySelector('a[aria-label*="@"], button[aria-label*="@"], [data-email]');
      if (acct) {
        const raw = acct.getAttribute('data-email') || acct.getAttribute('aria-label') || '';
        const m = raw.match(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/);
        if (m) email = m[0];
      }
    } catch (_) {}

    return {
      url: location.href,
      title: document.title,
      email: email,
      pools: capturedPools,
      rpcRows: capturedRpcRows,
      cards: cards,
      progressbars: progressbars,
      pageText: (document.body ? document.body.innerText : '').slice(0, 8000)
    };
  }

  function hasQuotaContent(payload) {
    if (payload.pools && payload.pools.length > 0) return true;
    if (payload.rpcRows && payload.rpcRows.length > 0) return true;
    if (payload.cards && payload.cards.length > 0) return true;
    if (payload.progressbars && payload.progressbars.length > 0) return true;
    return /\d{1,3}(?:\.\d+)?\s*%\s*(used|remaining|已用|剩余)/i.test(payload.pageText || '');
  }

  function sendSync(payload) {
    try {
      chrome.runtime.sendMessage({
        type: 'SYNC_QUOTA',
        provider: 'gemini',
        source: 'content_script',
        hasQuota: hasQuotaContent(payload),
        payload: payload
      });
    } catch (_) {}
  }

  let attempts = 0;
  let synced = false;
  function trySyncWithRetry() {
    const payload = extractPayload();
    if (hasQuotaContent(payload)) {
      synced = true;
      sendSync(payload);
      return;
    }
    attempts += 1;
    if (attempts < 12) {
      setTimeout(trySyncWithRetry, 850);
    } else if (!synced) {
      sendSync(payload);
    }
  }

  trySyncWithRetry();

  let observerTimer = null;
  const observer = new MutationObserver(() => {
    if (synced) return;
    clearTimeout(observerTimer);
    observerTimer = setTimeout(() => {
      const payload = extractPayload();
      if (hasQuotaContent(payload)) {
        synced = true;
        sendSync(payload);
        observer.disconnect();
      }
    }, 500);
  });
  observer.observe(document.documentElement, { childList: true, subtree: true });
  setTimeout(() => observer.disconnect(), 15000);

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (msg && msg.type === 'TRIGGER_SYNC') {
      const payload = extractPayload();
      sendSync(payload);
      sendResponse({ ok: true, foundQuota: hasQuotaContent(payload), cards: payload.cards.length });
      return true;
    }
    return false;
  });
})();
