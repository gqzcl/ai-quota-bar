(() => {
  async function syncChatGPT() {
    try {
      const sRes = await fetch('https://chatgpt.com/api/auth/session', { credentials: 'include' });
      if (!sRes.ok) return { ok: false, error: 'session_http_' + sRes.status };
      const session = await sRes.json();
      if (!session || !session.accessToken) return { ok: false, error: 'not_logged_in' };

      const accountId = (session.account && session.account.id) ? session.account.id : null;
      const email = (session.user && session.user.email) ? session.user.email : null;
      const headers = {
        Authorization: 'Bearer ' + session.accessToken,
        Accept: 'application/json'
      };
      if (accountId) headers['ChatGPT-Account-Id'] = accountId;

      const uRes = await fetch('https://chatgpt.com/backend-api/wham/usage', {
        credentials: 'include',
        headers
      });
      if (!uRes.ok) return { ok: false, error: 'usage_http_' + uRes.status };
      const usage = await uRes.json();

      chrome.runtime.sendMessage({
        type: 'SYNC_QUOTA',
        provider: 'chatgptCodex',
        payload: {
          accessToken: session.accessToken,
          accountId: accountId,
          email: email,
          usage: usage
        }
      });
      return { ok: true };
    } catch (e) {
      return { ok: false, error: String(e) };
    }
  }

  // Sync gently once after page load
  setTimeout(() => {
    syncChatGPT();
  }, 2500);

  chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
    if (msg && msg.type === 'TRIGGER_SYNC') {
      syncChatGPT().then(res => sendResponse(res));
      return true;
    }
    return false;
  });
})();
