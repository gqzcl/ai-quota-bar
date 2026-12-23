(() => {
  // Gently notify background worker after Gemini chat activity so quota refreshes automatically
  let debounceTimer = null;
  let lastNotifyAt = 0;
  const THROTTLE_MS = 120 * 1000;

  function scheduleNotify() {
    clearTimeout(debounceTimer);
    debounceTimer = setTimeout(() => {
      const now = Date.now();
      if (now - lastNotifyAt < THROTTLE_MS) return;
      lastNotifyAt = now;
      try {
        chrome.runtime.sendMessage({ type: 'CHAT_ACTIVITY', provider: 'gemini' });
      } catch (_) {}
    }, 6000);
  }

  const observer = new MutationObserver((mutations) => {
    for (const m of mutations) {
      if (m.addedNodes && m.addedNodes.length > 0) {
        scheduleNotify();
        return;
      }
    }
  });

  if (document.body) {
    observer.observe(document.body, { childList: true, subtree: true });
  }
})();
