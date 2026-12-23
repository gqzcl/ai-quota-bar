const HEALTH_URL = 'http://127.0.0.1:48921/health';
const connBadge = document.getElementById('connBadge');
const statusBox = document.getElementById('statusBox');
const syncGeminiBtn = document.getElementById('syncGeminiBtn');
const syncChatGPTBtn = document.getElementById('syncChatGPTBtn');

async function checkHealth() {
  try {
    const res = await fetch(HEALTH_URL, { cache: 'no-store' });
    if (res.ok) {
      connBadge.textContent = '已连接';
      connBadge.className = 'badge ok';
      return true;
    }
  } catch (_) {}
  connBadge.textContent = '未连接';
  connBadge.className = 'badge err';
  statusBox.textContent = '未检测到 AI Quota Bar 运行，请先启动菜单栏应用。';
  return false;
}

function renderSyncInfo(info) {
  if (!info) return;
  if (info.updatedAt) {
    const t = new Date(info.updatedAt).toLocaleTimeString();
    statusBox.textContent = `最近同步（${t}）：${info.message}（${info.metricsCount} 项）`;
  } else {
    statusBox.textContent = '已连接！插件会在后台自动每 5 分钟同步（也支持菜单栏刷新触发），无需常开额度网页。';
  }
}

function refreshLastSync() {
  chrome.runtime.sendMessage({ type: 'GET_LAST_SYNC' }, renderSyncInfo);
}

function runBackgroundSync(provider, btn, label) {
  const originalText = btn.textContent;
  btn.disabled = true;
  btn.textContent = `正在后台同步 ${label}…`;
  statusBox.textContent = `正在静默拉取 ${label} 额度，无需打开页面…`;
  chrome.runtime.sendMessage({ type: 'RUN_BACKGROUND_SYNC', provider }, (info) => {
    btn.disabled = false;
    btn.textContent = originalText;
    if (info) {
      renderSyncInfo(info);
    } else {
      refreshLastSync();
    }
  });
}

syncGeminiBtn.addEventListener('click', () => {
  runBackgroundSync('gemini', syncGeminiBtn, 'Gemini');
});

syncChatGPTBtn.addEventListener('click', () => {
  runBackgroundSync('chatgptCodex', syncChatGPTBtn, 'ChatGPT');
});

document.getElementById('openGeminiLink').addEventListener('click', (e) => {
  e.preventDefault();
  chrome.tabs.create({ url: 'https://gemini.google.com/usage', active: true });
});

(async () => {
  const ok = await checkHealth();
  if (ok) refreshLastSync();
})();
