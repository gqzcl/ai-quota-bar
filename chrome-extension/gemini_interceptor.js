(() => {
  if (window.__aiQuotaInterceptorInstalled) return;
  window.__aiQuotaInterceptorInstalled = true;
  window.__aiQuotaCaptured = window.__aiQuotaCaptured || { pools: [], rpcRows: [] };

  function scanForPools(obj, depth) {
    if (!obj || typeof obj !== 'object' || depth > 12) return null;
    if (Array.isArray(obj)) {
      for (let i = 0; i < obj.length; i++) {
        const found = scanForPools(obj[i], depth + 1);
        if (found) return found;
      }
      return null;
    }
    if (Array.isArray(obj.pools)) {
      const valid = obj.pools.filter(
        (p) =>
          p &&
          typeof p === 'object' &&
          ('poolType' in p || 'pool_type' in p) &&
          ('percentageUsed' in p || 'percentage_used' in p)
      );
      if (valid.length > 0) return valid;
    }
    for (const k in obj) {
      if (Object.prototype.hasOwnProperty.call(obj, k)) {
        const found = scanForPools(obj[k], depth + 1);
        if (found) return found;
      }
    }
    return null;
  }

  function parseBatchExecuteQuota(text) {
    if (!text || text.indexOf('qpEbW') === -1) return [];
    const lines = text.split('\n');
    const byWindow = new Map();
    const nowSec = Math.floor(Date.now() / 1000);

    function walkQuotaNodes(node, depth) {
      if (!Array.isArray(node) || depth > 10) return;
      if (
        node.length >= 4 &&
        Array.isArray(node[3]) &&
        typeof node[3][0] === 'number' &&
        node[3][0] > 1700000000 &&
        (node[2] === null || (typeof node[2] === 'number' && node[2] >= 0 && node[2] <= 100))
      ) {
        const pct = node[2] === null ? 0 : node[2];
        const resetEpoch = node[3][0];
        const deltaSec = resetEpoch - nowSec;
        const windowLabel = deltaSec <= 6 * 3600 ? '5h' : 'weekly';
        if (!byWindow.has(windowLabel)) {
          byWindow.set(windowLabel, {
            percentUsed: pct,
            resetEpochSec: resetEpoch,
            windowLabel
          });
        }
        return;
      }
      for (let i = 0; i < node.length; i++) {
        if (Array.isArray(node[i])) walkQuotaNodes(node[i], depth + 1);
      }
    }

    for (const line of lines) {
      if (line.indexOf('qpEbW') === -1) continue;
      try {
        const parsed = JSON.parse(line);
        if (!Array.isArray(parsed)) continue;
        for (const entry of parsed) {
          if (!Array.isArray(entry) || entry[1] !== 'qpEbW' || typeof entry[2] !== 'string') continue;
          const inner = JSON.parse(entry[2]);
          walkQuotaNodes(inner, 0);
        }
      } catch (_) {}
    }

    const ordered = [];
    if (byWindow.has('5h')) ordered.push(byWindow.get('5h'));
    if (byWindow.has('weekly')) ordered.push(byWindow.get('weekly'));
    return ordered;
  }

  function emitCaptured() {
    try {
      window.postMessage(
        {
          source: 'ai-quota-bar-interceptor',
          pools: window.__aiQuotaCaptured.pools || [],
          rpcRows: window.__aiQuotaCaptured.rpcRows || []
        },
        '*'
      );
    } catch (_) {}
  }

  function inspectText(url, text) {
    if (!text) return;
    let changed = false;
    if (url && url.indexOf('batchexecute') !== -1) {
      const rows = parseBatchExecuteQuota(text);
      if (rows.length > 0) {
        window.__aiQuotaCaptured.rpcRows = rows;
        changed = true;
      }
    }
    if (
      text.indexOf('percentageUsed') !== -1 ||
      text.indexOf('percentage_used') !== -1 ||
      text.indexOf('GXU_FIVE_HOURLY') !== -1 ||
      text.indexOf('GXU_WEEKLY') !== -1
    ) {
      try {
        const found = scanForPools(JSON.parse(text), 0);
        if (found && found.length > 0) {
          window.__aiQuotaCaptured.pools = found;
          changed = true;
        }
      } catch (_) {}
    }
    if (changed) emitCaptured();
  }

  const origFetch = window.fetch;
  if (typeof origFetch === 'function') {
    window.fetch = async function (...args) {
      const res = await origFetch.apply(this, args);
      try {
        const url = typeof args[0] === 'string' ? args[0] : (args[0] && args[0].url) || '';
        if (url.indexOf('gemini.google.com') !== -1 || url.startsWith('/')) {
          const clone = res.clone();
          clone.text().then((t) => inspectText(url, t)).catch(() => {});
        }
      } catch (_) {}
      return res;
    };
  }

  const origOpen = XMLHttpRequest.prototype.open;
  const origSend = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    this.__aiQuotaURL = String(url || '');
    return origOpen.call(this, method, url, ...rest);
  };
  XMLHttpRequest.prototype.send = function (...args) {
    this.addEventListener('load', function () {
      try {
        if (this.responseType === '' || this.responseType === 'text') {
          inspectText(this.__aiQuotaURL, this.responseText);
        }
      } catch (_) {}
    });
    return origSend.apply(this, args);
  };
})();
