import Foundation
import WebKit
import AIQuotaCore

struct WebSyncResult {
    let snapshot: QuotaSnapshot
    let accessToken: String?
    let accountId: String?
    let email: String?
}

@MainActor
final class WebSessionManager: NSObject {
    static let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15"

    private var hiddenWebViews: [UUID: WKWebView] = [:]

    /// Passively intercepts UsagePageQuery (`getUsageInfo.pools`) and `qpEbW` batchexecute RPC responses on gemini.google.com
    static let geminiObserverUserScript: String = """
    (() => {
      if (window.__aiQuotaObserverInstalled) return;
      window.__aiQuotaObserverInstalled = true;
      window.__aiQuotaGeminiPools = window.__aiQuotaGeminiPools || [];
      window.__aiQuotaGeminiRpcRows = window.__aiQuotaGeminiRpcRows || [];

      function scanForPools(obj, depth) {
        if (!obj || typeof obj !== 'object' || depth > 12) return;
        if (Array.isArray(obj)) {
          for (let i = 0; i < obj.length; i++) scanForPools(obj[i], depth + 1);
          return;
        }
        if (Array.isArray(obj.pools)) {
          const valid = obj.pools.filter(p => p && typeof p === 'object' && ('poolType' in p || 'pool_type' in p) && ('percentageUsed' in p || 'percentage_used' in p));
          if (valid.length > 0) {
            window.__aiQuotaGeminiPools = valid;
          }
        }
        for (const k in obj) {
          if (Object.prototype.hasOwnProperty.call(obj, k)) {
            scanForPools(obj[k], depth + 1);
          }
        }
      }

      function parseBatchExecuteQuota(text) {
        if (!text || text.indexOf('qpEbW') === -1) return;
        const lines = text.split('\\n');
        const rows = [];
        for (const line of lines) {
          if (line.indexOf('qpEbW') === -1) continue;
          try {
            const parsed = JSON.parse(line);
            if (!Array.isArray(parsed)) continue;
            for (const entry of parsed) {
              if (!Array.isArray(entry) || entry[1] !== 'qpEbW' || typeof entry[2] !== 'string') continue;
              const inner = JSON.parse(entry[2]);
              const list = Array.isArray(inner) && Array.isArray(inner[0]) ? inner[0] : (Array.isArray(inner) ? inner : []);
              for (const row of list) {
                if (!Array.isArray(row) || row.length < 3) continue;
                const pct = typeof row[2] === 'number' ? row[2] : null;
                if (pct === null) continue;
                const resetArr = Array.isArray(row[3]) ? row[3] : null;
                const resetEpoch = resetArr && typeof resetArr[0] === 'number' ? resetArr[0] : null;
                const meta = Array.isArray(row[0]) ? row[0].join('_') : '';
                rows.push({
                  percentUsed: pct,
                  resetEpochSec: resetEpoch,
                  windowLabel: rows.length === 0 ? '5h_' + meta : 'weekly_' + meta
                });
              }
            }
          } catch (_) {}
        }
        if (rows.length > 0) {
          window.__aiQuotaGeminiRpcRows = rows;
        }
      }

      function inspectResponseText(url, text) {
        if (!text) return;
        if (url && url.indexOf('batchexecute') !== -1) {
          parseBatchExecuteQuota(text);
        }
        if (text.indexOf('percentageUsed') !== -1 || text.indexOf('GXU_FIVE_HOURLY') !== -1 || text.indexOf('GXU_WEEKLY') !== -1) {
          try {
            scanForPools(JSON.parse(text), 0);
          } catch (_) {}
        }
      }

      const origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = async function(...args) {
          const res = await origFetch.apply(this, args);
          try {
            const url = typeof args[0] === 'string' ? args[0] : (args[0] && args[0].url) || '';
            if (url.indexOf('gemini.google.com') !== -1 || url.startsWith('/')) {
              const clone = res.clone();
              clone.text().then(t => inspectResponseText(url, t)).catch(() => {});
            }
          } catch (_) {}
          return res;
        };
      }

      const origOpen = XMLHttpRequest.prototype.open;
      const origSend = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function(method, url, ...rest) {
        this.__aiQuotaURL = String(url || '');
        return origOpen.call(this, method, url, ...rest);
      };
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load', function() {
          try {
            if (this.responseType === '' || this.responseType === 'text') {
              inspectResponseText(this.__aiQuotaURL, this.responseText);
            }
          } catch (_) {}
        });
        return origSend.apply(this, args);
      };
    })();
    """

    func makeConfiguration(for accountId: UUID, provider: ProviderType = .chatgptCodex) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore(forIdentifier: accountId)
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        if provider == .gemini {
            let script = WKUserScript(
                source: Self.geminiObserverUserScript,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            config.userContentController.addUserScript(script)
        }
        return config
    }

    func clearDataStore(for accountId: UUID) async {
        let store = WKWebsiteDataStore(forIdentifier: accountId)
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records)
        hiddenWebViews.removeValue(forKey: accountId)
    }

    func syncChatGPT(from webView: WKWebView, account: AccountConfig) async -> WebSyncResult {
        let script = """
        const result = { ok: false, error: null, session: null, usage: null };
        try {
          const sRes = await fetch('https://chatgpt.com/api/auth/session', { credentials: 'include' });
          if (!sRes.ok) {
            result.error = 'session_http_' + sRes.status;
            return JSON.stringify(result);
          }
          const session = await sRes.json();
          if (!session || !session.accessToken) {
            result.error = 'not_logged_in';
            return JSON.stringify(result);
          }
          result.session = {
            accessToken: session.accessToken,
            email: (session.user && session.user.email) ? session.user.email : null,
            accountId: (session.account && session.account.id) ? session.account.id : null
          };
          const headers = {
            'Authorization': 'Bearer ' + session.accessToken,
            'Accept': 'application/json'
          };
          if (result.session.accountId) {
            headers['ChatGPT-Account-Id'] = result.session.accountId;
          }
          const uRes = await fetch('https://chatgpt.com/backend-api/wham/usage', {
            credentials: 'include',
            headers
          });
          if (!uRes.ok) {
            result.error = 'usage_http_' + uRes.status;
            return JSON.stringify(result);
          }
          result.usage = await uRes.json();
          result.ok = true;
          return JSON.stringify(result);
        } catch (e) {
          result.error = String(e);
          return JSON.stringify(result);
        }
        """

        do {
            let raw = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            guard let jsonString = raw as? String,
                  let data = jsonString.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return WebSyncResult(
                    snapshot: QuotaSnapshot(accountId: account.id, status: .error("网页脚本未返回有效结果，请确认当前在 chatgpt.com 页面")),
                    accessToken: nil,
                    accountId: nil,
                    email: nil
                )
            }

            let sessionObj = obj["session"] as? [String: Any]
            let accessToken = sessionObj?["accessToken"] as? String
            let accountId = sessionObj?["accountId"] as? String
            let email = sessionObj?["email"] as? String

            if let usageObj = obj["usage"] as? [String: Any],
               let usageData = try? JSONSerialization.data(withJSONObject: usageObj) {
                let snapshot = ChatGPTCodexProvider.parseWhamUsage(
                    data: usageData,
                    accountId: account.id,
                    fallbackEmail: email
                )
                return WebSyncResult(snapshot: snapshot, accessToken: accessToken, accountId: accountId, email: email)
            }

            let errCode = (obj["error"] as? String) ?? "unknown"
            if errCode == "not_logged_in" {
                return WebSyncResult(
                    snapshot: QuotaSnapshot(accountId: account.id, status: .needsAuth("尚未检测到 ChatGPT 登录态，请先在下方网页完成登录")),
                    accessToken: nil,
                    accountId: nil,
                    email: nil
                )
            }

            let statusMsg = accessToken != nil
                ? "已获取到登录态，但暂未读取到额度接口（\(errCode)）。"
                : "同步失败：\(errCode)"
            return WebSyncResult(
                snapshot: QuotaSnapshot(accountId: account.id, status: .warning(statusMsg), accountEmail: email),
                accessToken: accessToken,
                accountId: accountId,
                email: email
            )
        } catch {
            return WebSyncResult(
                snapshot: QuotaSnapshot(accountId: account.id, status: .error("无法访问当前网页状态：\(error.localizedDescription)")),
                accessToken: nil,
                accountId: nil,
                email: nil
            )
        }
    }

    func syncGeminiPageStatus(from webView: WKWebView, account: AccountConfig) async -> WebSyncResult {
        let script = """
        const cards = [];
        try {
          const allEls = Array.from(document.querySelectorAll('section, article, li, div'));
          const seen = new Set();
          const titleMatchers = [
            /^(current\\s+usage|当前用量|当前使用|5[\\s\\-]*hour\\s+limit|5\\s*小时)/i,
            /^(weekly\\s+limit|每周限额|每周用量|周限额)/i
          ];
          for (const el of allEls) {
            const text = (el.innerText || '').trim();
            if (!text || text.length > 260) continue;
            if (!titleMatchers.some(r => r.test(text))) continue;
            const pctMatch = text.match(/(\\d{1,3}(?:\\.\\d+)?)\\s*%\\s*(used|remaining|left|已用|已使用|剩余|可用)/i);
            if (!pctMatch) continue;
            const firstLine = text.split(/\\r?\\n/)[0].trim();
            const key = firstLine.toLowerCase();
            if (seen.has(key)) continue;
            seen.add(key);
            const resetMatch = text.match(/Resets[^\\r\\n]{1,60}/i);
            const isRem = /remaining|left|剩余|可用/i.test(pctMatch[2]);
            cards.push({
              title: firstLine,
              percentUsed: isRem ? null : parseFloat(pctMatch[1]),
              percentRemaining: isRem ? parseFloat(pctMatch[1]) : null,
              resetText: resetMatch ? resetMatch[0].trim() : ''
            });
          }
        } catch (_) {}

        const bars = [];
        try {
          const els = document.querySelectorAll('[role="progressbar"]');
          for (const el of els) {
            const vn = parseFloat(el.getAttribute('aria-valuenow'));
            if (Number.isNaN(vn)) continue;
            const vm = parseFloat(el.getAttribute('aria-valuemax'));
            const label = el.getAttribute('aria-label') || '';
            const container = el.closest('section, article, li, tr, div') || el.parentElement;
            const parentText = (container && container.innerText) ? container.innerText.slice(0, 220) : '';
            bars.push({
              valueNow: vn,
              valueMax: (!Number.isNaN(vm) && vm > 0) ? vm : 100,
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
            const m = raw.match(/[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}/);
            if (m) email = m[0];
          }
        } catch (_) {}

        const payload = {
          url: location.href,
          title: document.title,
          email: email,
          pools: Array.isArray(window.__aiQuotaGeminiPools) ? window.__aiQuotaGeminiPools : [],
          rpcRows: Array.isArray(window.__aiQuotaGeminiRpcRows) ? window.__aiQuotaGeminiRpcRows : [],
          cards: cards,
          progressbars: bars,
          pageText: (document.body ? document.body.innerText : '').slice(0, 8000)
        };
        return JSON.stringify(payload);
        """

        do {
            let raw = try await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
            guard let jsonString = raw as? String,
                  let data = jsonString.data(using: .utf8) else {
                return WebSyncResult(
                    snapshot: QuotaSnapshot(accountId: account.id, status: .error("无法读取当前 Gemini 页面信息")),
                    accessToken: nil,
                    accountId: nil,
                    email: nil
                )
            }

            let snapshot = GeminiProvider.parseWebUsagePayload(data: data, accountId: account.id)
            return WebSyncResult(
                snapshot: snapshot,
                accessToken: nil,
                accountId: nil,
                email: snapshot.accountEmail
            )
        } catch {
            return WebSyncResult(
                snapshot: QuotaSnapshot(accountId: account.id, status: .error("读取网页失败：\(error.localizedDescription)")),
                accessToken: nil,
                accountId: nil,
                email: nil
            )
        }
    }

    func silentRefreshChatGPT(account: AccountConfig) async -> WebSyncResult? {
        let webView: WKWebView
        if let existing = hiddenWebViews[account.id] {
            webView = existing
        } else {
            let config = makeConfiguration(for: account.id, provider: .chatgptCodex)
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            wv.customUserAgent = Self.safariUserAgent
            hiddenWebViews[account.id] = wv
            webView = wv
        }

        if webView.url?.host?.contains("chatgpt.com") != true {
            webView.load(URLRequest(url: URL(string: "https://chatgpt.com")!))
            try? await Task.sleep(nanoseconds: 3_500_000_000)
        }

        let res = await syncChatGPT(from: webView, account: account)
        return res.snapshot.status.isHealthy ? res : nil
    }

    func silentRefreshGeminiWeb(account: AccountConfig) async -> WebSyncResult? {
        let webView: WKWebView
        if let existing = hiddenWebViews[account.id] {
            webView = existing
        } else {
            let config = makeConfiguration(for: account.id, provider: .gemini)
            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1024, height: 768), configuration: config)
            wv.customUserAgent = Self.safariUserAgent
            hiddenWebViews[account.id] = wv
            webView = wv
        }

        let usageURL = URL(string: "https://gemini.google.com/usage")!
        webView.load(URLRequest(url: usageURL))

        // Poll up to ~6 seconds for pools / progressbars / login redirect
        var lastResult: WebSyncResult?
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 800_000_000)
            let res = await syncGeminiPageStatus(from: webView, account: account)
            lastResult = res
            if case .ok = res.snapshot.status {
                return res
            }
            if case .needsAuth = res.snapshot.status {
                return res
            }
        }
        return lastResult
    }
}
