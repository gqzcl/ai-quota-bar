const HEALTH_ENDPOINT = 'http://127.0.0.1:48921/health';
const SYNC_ENDPOINT = 'http://127.0.0.1:48921/sync';
const PENDING_ENDPOINT = 'http://127.0.0.1:48921/pending-refresh';

const PERIODIC_ALARM = 'ai-quota-bar-periodic-sync';
const POLL_PENDING_ALARM = 'ai-quota-bar-poll-pending';

let lastSyncInfo = {
  ok: null,
  provider: null,
  message: '尚未同步',
  metricsCount: 0,
  updatedAt: null
};

let geminiSyncInFlight = null;
let lastGeminiChatSyncAt = 0;
let pendingTabWaiters = [];

function ensureAlarms() {
  chrome.alarms.get(PERIODIC_ALARM, (existing) => {
    if (!existing) {
      chrome.alarms.create(PERIODIC_ALARM, { periodInMinutes: 5 });
    }
  });
  chrome.alarms.get(POLL_PENDING_ALARM, (existing) => {
    if (!existing) {
      chrome.alarms.create(POLL_PENDING_ALARM, { periodInMinutes: 1 });
    }
  });
}

async function isAppAlive() {
  try {
    const res = await fetch(HEALTH_ENDPOINT, { cache: 'no-store' });
    return res.ok;
  } catch (_) {
    return false;
  }
}

async function postSync(provider, payload) {
  try {
    const res = await fetch(SYNC_ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ provider, payload })
    });
    const data = await res.json().catch(() => ({ ok: res.ok }));
    lastSyncInfo = {
      ok: !!data.ok,
      provider,
      message: data.message || (data.ok ? '同步成功' : '同步失败'),
      metricsCount: data.metricsCount || 0,
      updatedAt: new Date().toISOString()
    };
    return lastSyncInfo;
  } catch (_) {
    lastSyncInfo = {
      ok: false,
      provider,
      message: '无法连接 AI Quota Bar（请确认菜单栏应用正在运行）',
      metricsCount: 0,
      updatedAt: new Date().toISOString()
    };
    return lastSyncInfo;
  }
}

function resolveTabWaiters(provider, hasQuota, info) {
  if (provider !== 'gemini') return;
  const remaining = [];
  for (const waiter of pendingTabWaiters) {
    if (hasQuota || info?.ok === false) {
      waiter.resolve(info);
    } else {
      remaining.push(waiter);
    }
  }
  pendingTabWaiters = remaining;
}

function parseBatchExecuteQuotaText(text) {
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

function extractEmbeddedPoolsFromHTML(html) {
  if (!html) return [];
  const pools = [];
  const regex = /"poolType"\s*:\s*"(GXU_[A-Z_]+)"[\s\S]{0,220}?"percentageUsed"\s*:\s*(\d{1,3}(?:\.\d+)?)(?:[\s\S]{0,220}?"windowRefreshesAt"\s*:\s*"([^"]+)")?/g;
  let m;
  const seen = new Set();
  while ((m = regex.exec(html)) !== null) {
    const poolType = m[1];
    if (seen.has(poolType)) continue;
    seen.add(poolType);
    const entry = {
      poolType,
      percentageUsed: parseFloat(m[2])
    };
    if (m[3]) {
      entry.gxu = { windowRefreshesAt: m[3] };
    }
    pools.push(entry);
  }
  return pools;
}

// Tier 1: Zero-tab background fetch via HTML + batchexecute qpEbW
async function tryGeminiZeroTabFetch() {
  try {
    const pageRes = await fetch('https://gemini.google.com/usage', {
      method: 'GET',
      credentials: 'include',
      redirect: 'follow',
      cache: 'no-store'
    });
    if (!pageRes.ok) return null;
    if (pageRes.url && pageRes.url.includes('accounts.google.com')) {
      return { needsAuth: true };
    }
    const html = await pageRes.text();

    // 1a. Check if pools JSON is directly embedded in initial HTML
    const pools = extractEmbeddedPoolsFromHTML(html);
    if (pools.length > 0) {
      return {
        url: 'https://gemini.google.com/usage',
        pools,
        rpcRows: [],
        cards: [],
        progressbars: [],
        pageText: html.includes('Get 5x more usage with AI Ultra') ? 'Get 5x more usage with AI Ultra' : ''
      };
    }

    // 1b. Try batchexecute qpEbW RPC with SNlM0e anti-CSRF token
    const atMatch = html.match(/"SNlM0e"\s*:\s*"([^"]+)"/);
    const blMatch = html.match(/"cfb2h"\s*:\s*"([^"]+)"/);
    const sidMatch = html.match(/"FdrFJe"\s*:\s*"([^"]+)"/);
    if (atMatch && atMatch[1]) {
      const params = new URLSearchParams({
        rpcids: 'qpEbW',
        'source-path': '/usage',
        rt: 'c'
      });
      if (blMatch && blMatch[1]) params.set('bl', blMatch[1]);
      if (sidMatch && sidMatch[1]) params.set('f.sid', sidMatch[1]);

      const body = new URLSearchParams({
        'f.req': JSON.stringify([[['qpEbW', '[]', null, 'generic']]]),
        at: atMatch[1]
      });

      const rpcRes = await fetch(`https://gemini.google.com/_/BardChatUi/data/batchexecute?${params.toString()}`, {
        method: 'POST',
        credentials: 'include',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded;charset=UTF-8'
        },
        body: body.toString()
      });

      if (rpcRes.ok) {
        const rpcText = await rpcRes.text();
        const rpcRows = parseBatchExecuteQuotaText(rpcText);
        if (rpcRows.length > 0) {
          return {
            url: 'https://gemini.google.com/usage',
            pools: [],
            rpcRows,
            cards: [],
            progressbars: [],
            pageText: html.includes('Get 5x more usage with AI Ultra') ? 'Get 5x more usage with AI Ultra' : ''
          };
        }
      }
    }
  } catch (_) {}
  return null;
}

// Tier 2: Silent background tab fallback (always closes temporary tab in finally)
async function syncGeminiViaSilentTab() {
  let tempTabId = null;
  try {
    const existingTabs = await chrome.tabs.query({ url: ['https://gemini.google.com/usage*'] });
    const waitForSync = new Promise((resolve) => {
      const timer = setTimeout(() => resolve(null), 11000);
      pendingTabWaiters.push({
        resolve: (info) => {
          clearTimeout(timer);
          resolve(info);
        }
      });
    });

    if (existingTabs.length > 0 && existingTabs[0].id != null) {
      await chrome.tabs.reload(existingTabs[0].id);
    } else {
      const created = await chrome.tabs.create({
        url: 'https://gemini.google.com/usage',
        active: false
      });
      tempTabId = created.id ?? null;
    }

    const result = await waitForSync;
    return result;
  } catch (_) {
    return null;
  } finally {
    if (tempTabId != null) {
      try {
        await chrome.tabs.remove(tempTabId);
      } catch (_) {}
    }
  }
}

async function syncGeminiBackground() {
  if (geminiSyncInFlight) return geminiSyncInFlight;
  geminiSyncInFlight = (async () => {
    const alive = await isAppAlive();
    if (!alive) return null;

    // Tier 1: zero-tab direct fetch
    const direct = await tryGeminiZeroTabFetch();
    if (direct && direct.needsAuth) {
      return await postSync('gemini', {
        url: 'https://accounts.google.com/',
        pools: [],
        rpcRows: [],
        cards: [],
        progressbars: [],
        pageText: 'Sign in'
      });
    }

    const directCount = direct
      ? (direct.pools?.length || 0) + (direct.rpcRows?.length || 0)
      : 0;
    if (direct && directCount >= 2) {
      return await postSync('gemini', direct);
    }

    // Tier 2: silent auto-closing background tab (also used if Tier 1 only returned 1 window)
    const tabResult = await syncGeminiViaSilentTab();
    if (tabResult && tabResult.ok && (tabResult.metricsCount || 0) >= 2) {
      return tabResult;
    }

    // Fallback to Tier 1's partial result (better than nothing) or tabResult
    if (direct && directCount > 0) {
      return await postSync('gemini', direct);
    }
    return tabResult || lastSyncInfo;
  })().finally(() => {
    geminiSyncInFlight = null;
  });

  return geminiSyncInFlight;
}

async function syncChatGPTBackground() {
  const alive = await isAppAlive();
  if (!alive) return null;

  try {
    const sRes = await fetch('https://chatgpt.com/api/auth/session', { credentials: 'include', cache: 'no-store' });
    if (!sRes.ok) return null;
    const session = await sRes.json();
    if (!session || !session.accessToken) return null;

    const accountId = session.account && session.account.id ? session.account.id : null;
    const email = session.user && session.user.email ? session.user.email : null;
    const headers = {
      Authorization: 'Bearer ' + session.accessToken,
      Accept: 'application/json'
    };
    if (accountId) headers['ChatGPT-Account-Id'] = accountId;

    const uRes = await fetch('https://chatgpt.com/backend-api/wham/usage', {
      credentials: 'include',
      headers
    });
    if (!uRes.ok) return null;
    const usage = await uRes.json();

    return await postSync('chatgptCodex', {
      accessToken: session.accessToken,
      accountId,
      email,
      usage
    });
  } catch (_) {
    return null;
  }
}

async function pollPendingRefreshes() {
  try {
    const res = await fetch(PENDING_ENDPOINT, { cache: 'no-store' });
    if (!res.ok) return;
    const data = await res.json();
    const providers = Array.isArray(data.providers) ? data.providers : [];
    for (const p of providers) {
      if (p === 'gemini') {
        await syncGeminiBackground();
      } else if (p === 'chatgptCodex') {
        await syncChatGPTBackground();
      }
    }
  } catch (_) {}
}

ensureAlarms();

chrome.runtime.onInstalled.addListener(() => {
  ensureAlarms();
  setTimeout(() => {
    syncGeminiBackground();
    syncChatGPTBackground();
  }, 2500);
});

chrome.runtime.onStartup.addListener(() => {
  ensureAlarms();
  setTimeout(() => {
    syncGeminiBackground();
    syncChatGPTBackground();
  }, 4000);
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === PERIODIC_ALARM) {
    syncGeminiBackground();
    syncChatGPTBackground();
  } else if (alarm.name === POLL_PENDING_ALARM) {
    pollPendingRefreshes();
  }
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (!msg) return false;

  if (msg.type === 'SYNC_QUOTA') {
    postSync(msg.provider, msg.payload).then((info) => {
      resolveTabWaiters(msg.provider, !!msg.hasQuota, info);
      sendResponse(info);
    });
    return true;
  }

  if (msg.type === 'RUN_BACKGROUND_SYNC') {
    const task = msg.provider === 'chatgptCodex' ? syncChatGPTBackground() : syncGeminiBackground();
    task.then((info) => sendResponse(info || lastSyncInfo));
    return true;
  }

  if (msg.type === 'CHAT_ACTIVITY' && msg.provider === 'gemini') {
    const now = Date.now();
    if (now - lastGeminiChatSyncAt > 120 * 1000) {
      lastGeminiChatSyncAt = now;
      syncGeminiBackground();
    }
    sendResponse({ ok: true });
    return false;
  }

  if (msg.type === 'GET_LAST_SYNC') {
    sendResponse(lastSyncInfo);
    return true;
  }

  return false;
});
