import Foundation
import Testing
@testable import AIQuotaCore

@Suite("Provider Parsing & Storage Tests")
struct ProviderParsingTests {

    private func approxEqual(_ lhs: Double, _ rhs: Double, tolerance: Double = 0.01) -> Bool {
        abs(lhs - rhs) <= tolerance
    }

    // MARK: - ChatGPT / Codex

    @Test("ChatGPT wham/usage parses primary, secondary, code review windows and credits")
    func chatGPTWhamUsageWithPrimarySecondaryAndCredits() {
        let json = """
        {
          "plan_type": "plus",
          "email": "alice@example.com",
          "rate_limit": {
            "allowed": true,
            "limit_reached": false,
            "primary_window": {
              "used_percent": 32,
              "limit_window_seconds": 18000,
              "reset_after_seconds": 12000,
              "reset_at": 1800000000
            },
            "secondary_window": {
              "used_percent": 15,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 500000,
              "reset_at": 1800500000
            }
          },
          "code_review_rate_limit": {
            "primary_window": {
              "used_percent": 10,
              "limit_window_seconds": 604800,
              "reset_at": 1800500000
            }
          },
          "credits": {
            "has_credits": true,
            "unlimited": false,
            "balance": "12.50"
          }
        }
        """.data(using: .utf8)!

        let accId = UUID()
        let snap = ChatGPTCodexProvider.parseWhamUsage(data: json, accountId: accId)

        #expect(snap.status == .ok)
        #expect(snap.planLabel == "Plus")
        #expect(snap.accountEmail == "alice@example.com")
        #expect(snap.metrics.count == 4)

        if case .percentage(let remaining, let used, let resetAt, _) = snap.metrics[0].kind {
            #expect(approxEqual(remaining, 68))
            #expect(approxEqual(used, 32))
            #expect(approxEqual(resetAt?.timeIntervalSince1970 ?? 0, 1800000000, tolerance: 1))
            #expect(snap.metrics[0].title == "5 小时额度")
            #expect(snap.metrics[0].isPrimary)
        } else {
            Issue.record("Expected percentage metric for primary_window")
        }

        if case .percentage(let remaining, _, _, _) = snap.metrics[1].kind {
            #expect(approxEqual(remaining, 85))
            #expect(snap.metrics[1].title == "每周额度")
        } else {
            Issue.record("Expected percentage metric for secondary_window")
        }

        if case .currency(let remaining, _, _, let currency, _) = snap.metrics[3].kind {
            #expect(approxEqual(remaining ?? 0, 12.50))
            #expect(currency == "USD")
        } else {
            Issue.record("Expected currency metric for credits")
        }
    }

    @Test("ChatGPT wham/usage handles null secondary_window and limit_reached")
    func chatGPTWhamUsageWithNullSecondaryWindowAndLimitReached() {
        let json = """
        {
          "plan_type": "pro",
          "rate_limit": {
            "allowed": false,
            "limit_reached": true,
            "primary_window": {
              "used_percent": 100,
              "limit_window_seconds": 604800,
              "reset_after_seconds": 3600
            },
            "secondary_window": null
          }
        }
        """.data(using: .utf8)!

        let snap = ChatGPTCodexProvider.parseWhamUsage(data: json, accountId: UUID(), fallbackEmail: "bob@example.com")
        #expect(snap.planLabel == "Pro")
        #expect(snap.accountEmail == "bob@example.com")
        if case .warning = snap.status {
            // ok
        } else {
            Issue.record("Expected warning status when limit_reached is true")
        }
        #expect(snap.metrics.count == 1)
        if case .percentage(let remaining, _, _, _) = snap.metrics[0].kind {
            #expect(approxEqual(remaining, 0))
        } else {
            Issue.record("Expected percentage metric")
        }
    }

    // MARK: - Gemini

    @Test("Gemini retrieveUserQuota deduplicates and sorts buckets ascending")
    func geminiRetrieveUserQuotaBuckets() {
        let json = """
        {
          "buckets": [
            {
              "modelId": "gemini-2.5-flash",
              "remainingFraction": 0.92,
              "resetTime": "2026-12-22T05:00:00Z"
            },
            {
              "modelId": "gemini-2.5-pro",
              "remainingFraction": 0.35,
              "resetTime": "2026-12-22T04:00:00Z"
            },
            {
              "modelId": "gemini-2.5-pro",
              "remainingFraction": 0.28,
              "resetTime": "2026-12-22T04:00:00Z"
            }
          ]
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseRetrieveUserQuota(
            data: json,
            accountId: UUID(),
            planLabel: "Google AI Pro",
            email: "dev@gmail.com"
        )

        #expect(snap.status == .ok)
        #expect(snap.planLabel == "Google AI Pro")
        #expect(snap.metrics.count == 2)

        if case .percentage(let remaining, let used, let resetAt, _) = snap.metrics[0].kind {
            #expect(snap.metrics[0].isPrimary)
            #expect(approxEqual(remaining, 28.0))
            #expect(approxEqual(used, 72.0))
            #expect(resetAt != nil)
        } else {
            Issue.record("Expected percentage metric")
        }
    }

    // MARK: - OpenRouter

    @Test("OpenRouter credits computes remaining balance")
    func openRouterCreditsParsing() {
        let json = """
        {
          "data": {
            "total_credits": 50.0,
            "total_usage": 18.75
          }
        }
        """.data(using: .utf8)!

        let snap = OpenRouterProvider.parseCredits(data: json, accountId: UUID())
        #expect(snap != nil)
        #expect(snap?.status == .ok)
        if case .currency(let remaining, let used, let total, let currency, _) = snap?.metrics[0].kind {
            #expect(approxEqual(remaining ?? 0, 31.25, tolerance: 0.001))
            #expect(approxEqual(used ?? 0, 18.75, tolerance: 0.001))
            #expect(approxEqual(total ?? 0, 50.0, tolerance: 0.001))
            #expect(currency == "USD")
        } else {
            Issue.record("Expected currency metric")
        }
    }

    @Test("OpenRouter key fallback parses key-scoped limit")
    func openRouterKeyFallbackParsing() {
        let json = """
        {
          "data": {
            "label": "sk-or-test",
            "usage": 4.2,
            "usage_daily": 0.5,
            "usage_monthly": 4.2,
            "limit": 10.0,
            "limit_remaining": 5.8
          }
        }
        """.data(using: .utf8)!

        let snap = OpenRouterProvider.parseKeyInfo(data: json, accountId: UUID())
        if case .warning = snap.status {
            // expected
        } else {
            Issue.record("Expected warning status for standard key fallback")
        }
        if case .currency(let remaining, _, _, let currency, _) = snap.metrics[0].kind {
            #expect(approxEqual(remaining ?? 0, 5.8, tolerance: 0.001))
            #expect(currency == "USD")
        } else {
            Issue.record("Expected currency metric")
        }
    }

    // MARK: - DeepSeek

    @Test("DeepSeek parses multi-currency string balances")
    func deepSeekMultiCurrencyBalance() {
        let json = """
        {
          "is_available": true,
          "balance_infos": [
            {
              "currency": "CNY",
              "total_balance": "48.20",
              "granted_balance": "8.20",
              "topped_up_balance": "40.00"
            },
            {
              "currency": "USD",
              "total_balance": "2.50",
              "granted_balance": "0.00",
              "topped_up_balance": "2.50"
            }
          ]
        }
        """.data(using: .utf8)!

        let snap = DeepSeekProvider.parseBalance(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "CNY")
        #expect(snap.metrics.count == 2)

        if case .currency(let remaining, _, _, let currency, let subtitle) = snap.metrics[0].kind {
            #expect(approxEqual(remaining ?? 0, 48.20, tolerance: 0.001))
            #expect(currency == "CNY")
            #expect(subtitle?.contains("¥40.00") == true)
            #expect(subtitle?.contains("¥8.20") == true)
        } else {
            Issue.record("Expected currency metric for CNY")
        }
    }

    // MARK: - OpenAI API Costs

    @Test("OpenAI organization costs sums buckets and applies budget")
    func openAIAPICostsAndBudget() {
        let json = """
        {
          "object": "page",
          "data": [
            {
              "start_time": 1796083200,
              "end_time": 1796169600,
              "results": [
                { "amount": { "value": 4.25, "currency": "usd" } },
                { "amount": { "value": 1.00, "currency": "usd" } }
              ]
            },
            {
              "start_time": 1797811200,
              "end_time": 1797897600,
              "results": [
                { "amount": { "value": 2.33, "currency": "usd" } }
              ]
            }
          ],
          "has_more": false,
          "next_page": null
        }
        """.data(using: .utf8)!

        let page = OpenAIAPIProvider.parseCostsPage(data: json, todayStartTimestamp: 1797811200)
        #expect(page != nil)
        #expect(approxEqual(page!.monthSum, 7.58, tolerance: 0.001))
        #expect(approxEqual(page!.todaySum, 2.33, tolerance: 0.001))
        #expect(page!.hasMore == false)

        let snap = OpenAIAPIProvider.buildSnapshot(
            accountId: UUID(),
            monthUsed: page!.monthSum,
            todayUsed: page!.todaySum,
            monthlyBudgetUSD: 25.0
        )
        #expect(snap.status == .ok)
        if case .currency(let remaining, let used, let total, _, _) = snap.metrics[0].kind {
            #expect(approxEqual(remaining ?? 0, 17.42, tolerance: 0.001))
            #expect(approxEqual(used ?? 0, 7.58, tolerance: 0.001))
            #expect(approxEqual(total ?? 0, 25.0, tolerance: 0.001))
        } else {
            Issue.record("Expected currency metric")
        }
    }

    // MARK: - Anthropic API Cost Report (cents -> USD)

    @Test("Anthropic cost_report converts cents string to USD")
    func anthropicAPICostReportCentsConversion() {
        let json = """
        {
          "data": [
            {
              "starting_at": "2026-12-01T00:00:00Z",
              "ending_at": "2026-12-02T00:00:00Z",
              "results": [
                { "amount": "650", "currency": "USD" },
                { "amount": "125.5", "currency": "USD" }
              ]
            }
          ]
        }
        """.data(using: .utf8)!

        let snap = AnthropicAPIProvider.parseCostReport(
            data: json,
            accountId: UUID(),
            monthlyBudgetUSD: 20.0
        )
        #expect(snap.status == .ok)
        if case .currency(let remaining, let used, _, let currency, _) = snap.metrics[0].kind {
            #expect(approxEqual(used ?? 0, 7.755, tolerance: 0.001))
            #expect(approxEqual(remaining ?? 0, 12.245, tolerance: 0.001))
            #expect(currency == "USD")
        } else {
            Issue.record("Expected currency metric")
        }
    }

    // MARK: - SiliconFlow

    @Test("SiliconFlow parses totalBalance, chargeBalance and balance")
    func siliconFlowUserInfoParsing() {
        let json = """
        {
          "code": 200,
          "message": "success",
          "status": true,
          "data": {
            "id": "u123",
            "name": "gqz",
            "email": "gqz@example.com",
            "balance": "14.00",
            "chargeBalance": "20.50",
            "totalBalance": "34.50"
          }
        }
        """.data(using: .utf8)!

        let snap = SiliconFlowProvider.parseUserInfo(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "CNY")
        #expect(snap.accountEmail == "gqz@example.com")
        if case .currency(let remaining, _, _, let currency, _) = snap.metrics[0].kind {
            #expect(approxEqual(remaining ?? 0, 34.50, tolerance: 0.001))
            #expect(currency == "CNY")
        } else {
            Issue.record("Expected currency metric")
        }
    }

    // MARK: - JWT Decoder

    @Test("JWTDecoder extracts base64url email, exp and OpenAI claims")
    func jwtDecoderBase64URL() {
        let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let payloadJSON = """
        {"email":"user@example.com","exp":1893456000,"https://api.openai.com/auth":{"chatgpt_account_id":"acc-123","chatgpt_plan_type":"plus"}}
        """
        let payload = Data(payloadJSON.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")

        let token = "\(header).\(payload).signature"
        let claims = JWTDecoder.decode(token)
        #expect(claims != nil)
        #expect(claims?.email == "user@example.com")
        #expect(claims?.chatGPTAccountId == "acc-123")
        #expect(claims?.chatGPTPlanType == "plus")
        #expect(approxEqual(claims?.expiration?.timeIntervalSince1970 ?? 0, 1893456000, tolerance: 1))
    }

    // MARK: - AppStorage & POSIX 0o600

    @Test("AppStorage saves accounts and protects secrets.json with 0o600")
    func appStorageCRUDAndSecretPermissions() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ai-quota-bar-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let storage = AppStorage(baseDirectory: tmpDir)

        let acc1 = AccountConfig(name: "ChatGPT Plus", provider: .chatgptCodex, authMode: .localCLI, pinnedInMenuBar: true)
        let acc2 = AccountConfig(name: "DeepSeek", provider: .deepSeek, authMode: .apiKey)
        try storage.saveAccounts([acc1, acc2])

        let loaded = storage.loadAccounts()
        #expect(loaded.count == 2)
        #expect(loaded[0].name == "ChatGPT Plus")
        #expect(loaded[0].pinnedInMenuBar)

        try storage.saveSecret(AccountSecret(apiKey: "sk-test-secret-value"), for: acc2.id)
        let loadedSecret = storage.secret(for: acc2.id)
        #expect(loadedSecret?.apiKey == "sk-test-secret-value")

        let attrs = try FileManager.default.attributesOfItem(atPath: storage.secretsURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        try storage.removeSecret(for: acc2.id)
        #expect(storage.secret(for: acc2.id) == nil)
    }

    // MARK: - Google Antigravity (AGY)

    @Test("AGY usage --json envelope parses groups, buckets, epoch-0 reset_time and primary selection")
    func agyUsageEnvelopeParsing() {
        let json = """
        {
          "command": {
            "name": "usage",
            "data": {
              "plan_name": "Google AI Pro",
              "email": "dev@example.com",
              "groups": [
                {
                  "id": "gemini",
                  "display_name": "Gemini",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "remaining_fraction": 0.72,
                      "reset_time": "2026-12-22T02:00:00Z"
                    },
                    {
                      "id": "gemini-weekly",
                      "remaining_fraction": 1.0,
                      "reset_time": "1970-01-01T00:00:00Z"
                    }
                  ]
                },
                {
                  "id": "3p",
                  "display_name": "Claude / GPT",
                  "buckets": [
                    {
                      "id": "3p-5h",
                      "remaining_fraction": 0.40,
                      "reset_time": "2026-12-22T03:00:00Z"
                    },
                    {
                      "id": "3p-weekly",
                      "remaining_fraction": 0.85,
                      "reset_time": "2026-12-27T00:00:00Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let snap = AntigravityProvider.parseAgyUsageJSON(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "Google AI Pro")
        #expect(snap.accountEmail == "dev@example.com")
        #expect(snap.metrics.count == 4)

        // Untouched bucket with epoch-0 reset_time must have resetAt == nil
        if case .percentage(let remaining, _, let resetAt, _) = snap.metrics[1].kind {
            #expect(approxEqual(remaining, 100.0))
            #expect(resetAt == nil)
        } else {
            Issue.record("Expected percentage metric for gemini-weekly")
        }

        // Lowest remaining bucket (3p-5h = 40%) must be primary
        let primary = snap.metrics.first(where: \.isPrimary)
        #expect(primary != nil)
        #expect(primary?.title == "第三方模型 · 5 小时额度")
        if case .percentage(let remaining, let used, let resetAt, _) = primary?.kind {
            #expect(approxEqual(remaining, 40.0))
            #expect(approxEqual(used, 60.0))
            #expect(resetAt != nil)
        } else {
            Issue.record("Expected percentage metric for primary bucket")
        }
    }

    @Test("AGY usage --json handles Workspace summary without 5h/weekly buckets")
    func agyUsageWorkspaceSummaryFallback() {
        let json = """
        {
          "data": {
            "planName": "Team Standard",
            "email": "user@company.com",
            "summary": "Gemini Teams Quota · 组织共享配额汇总"
          }
        }
        """.data(using: .utf8)!

        let snap = AntigravityProvider.parseAgyUsageJSON(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "Team Standard")
        #expect(snap.accountEmail == "user@company.com")
        #expect(snap.metrics.count == 1)
        if case .status(let label, let detail) = snap.metrics[0].kind {
            #expect(label == "Team Standard")
            #expect(detail?.contains("Gemini Teams Quota") == true)
        } else {
            Issue.record("Expected status metric for Workspace summary")
        }
    }

    // MARK: - Gemini Web (gemini.google.com/usage)

    @Test("Gemini Web UsagePageQuery pools parses 5-hour and weekly quotas")
    func geminiWebUsagePageQueryPoolsParsing() {
        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "email": "me@gmail.com",
          "pools": [
            {
              "poolType": "GXU_FIVE_HOURLY",
              "percentageUsed": 15.5,
              "gxu": {
                "windowRefreshesAt": "2026-12-22T02:00:00Z"
              }
            },
            {
              "poolType": "GXU_WEEKLY",
              "percentageUsed": 42.1,
              "gxu": {
                "windowRefreshesAt": "2026-12-26T00:00:00Z"
              }
            }
          ],
          "pageText": "Google AI Pro"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "AI Pro")
        #expect(snap.accountEmail == "me@gmail.com")
        #expect(snap.metrics.count == 2)

        if case .percentage(let rem5h, let used5h, let reset5h, _) = snap.metrics[0].kind {
            #expect(snap.metrics[0].title == "5 小时额度")
            #expect(approxEqual(rem5h, 84.5))
            #expect(approxEqual(used5h, 15.5))
            #expect(reset5h != nil)
        } else {
            Issue.record("Expected percentage metric for GXU_FIVE_HOURLY")
        }

        // Weekly (57.9% remaining) is lower than 5-hour (84.5%), so it must be marked primary
        if case .percentage(let remWk, let usedWk, let resetWk, _) = snap.metrics[1].kind {
            #expect(snap.metrics[1].title == "每周额度")
            #expect(snap.metrics[1].isPrimary)
            #expect(approxEqual(remWk, 57.9))
            #expect(approxEqual(usedWk, 42.1))
            #expect(resetWk != nil)
        } else {
            Issue.record("Expected percentage metric for GXU_WEEKLY")
        }
    }

    @Test("Gemini Web DOM progressbar fallback parses Chinese and English bars")
    func geminiWebDOMProgressbarFallback() {
        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "pools": [],
          "progressbars": [
            {
              "valueNow": 25,
              "valueMax": 100,
              "label": "5 小时限额",
              "contextText": "5 小时已用 25%"
            },
            {
              "valueNow": 60,
              "valueMax": 100,
              "label": "Weekly limit",
              "contextText": "Weekly limit 60% used"
            }
          ],
          "pageText": "Usage limits"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.metrics.count == 2)
        if case .percentage(let rem5h, _, _, _) = snap.metrics[0].kind {
            #expect(snap.metrics[0].title == "5 小时额度")
            #expect(approxEqual(rem5h, 75.0))
        } else {
            Issue.record("Expected percentage metric for 5-hour bar")
        }
        if case .percentage(let remWk, _, _, _) = snap.metrics[1].kind {
            #expect(snap.metrics[1].title == "每周额度")
            #expect(snap.metrics[1].isPrimary)
            #expect(approxEqual(remWk, 40.0))
        } else {
            Issue.record("Expected percentage metric for weekly bar")
        }
    }

    @Test("Gemini Web login redirect returns needsAuth")
    func geminiWebLoginRedirectNeedsAuth() {
        let json = """
        {
          "url": "https://accounts.google.com/v3/signin/identifier",
          "pools": [],
          "progressbars": [],
          "pageText": "Sign in to continue to Gemini"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID())
        if case .needsAuth = snap.status {
            // ok
        } else {
            Issue.record("Expected needsAuth when redirected to accounts.google.com")
        }
    }

    @Test("Gemini Web real screenshot layout parses Current usage, Weekly limit and reset times")
    func geminiWebRealScreenshotLayoutParsing() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 0, minute: 11))!

        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "pools": [],
          "cards": [],
          "progressbars": [],
          "pageText": "Usage limits\\nYour plan's limits apply to advanced models and features.\\nUpdated just now\\nCurrent usage\\n6% used\\nResets at 1:17 AM\\nWeekly limit\\n3% used\\nResets Dec 23 at 1:17 AM\\nGet 5x more usage with AI Ultra\\n$99.99/month\\nUpgrade"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID(), now: now)
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "AI Pro")
        #expect(snap.metrics.count == 2)

        // Current usage = 6% used -> 94% remaining (primary because 94 < 97)
        if case .percentage(let rem5h, let used5h, let reset5h, _) = snap.metrics[0].kind {
            #expect(snap.metrics[0].title == "5 小时额度")
            #expect(snap.metrics[0].isPrimary)
            #expect(approxEqual(rem5h, 94.0))
            #expect(approxEqual(used5h, 6.0))
            #expect(reset5h != nil)
        } else {
            Issue.record("Expected percentage metric for Current usage")
        }

        // Weekly limit = 3% used -> 97% remaining
        if case .percentage(let remWk, let usedWk, let resetWk, _) = snap.metrics[1].kind {
            #expect(snap.metrics[1].title == "每周额度")
            #expect(approxEqual(remWk, 97.0))
            #expect(approxEqual(usedWk, 3.0))
            #expect(resetWk != nil)
        } else {
            Issue.record("Expected percentage metric for Weekly limit")
        }
    }

    @Test("Gemini Web structured cards array parses percentages and reset texts")
    func geminiWebCardsArrayParsing() {
        let now = Date(timeIntervalSince1970: 1797869400)
        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "cards": [
            {
              "title": "Current usage",
              "percentUsed": 12,
              "resetText": "Resets at 3:30 AM"
            },
            {
              "title": "Weekly limit",
              "percentUsed": 45,
              "resetText": "Resets Dec 25 at 12:00 PM"
            }
          ],
          "pageText": "Usage limits\\nGet 5x more usage with AI Ultra"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID(), now: now)
        #expect(snap.status == .ok)
        #expect(snap.metrics.count == 2)
        if case .percentage(let rem5h, _, let reset5h, _) = snap.metrics[0].kind {
            #expect(approxEqual(rem5h, 88.0))
            #expect(reset5h != nil)
        } else {
            Issue.record("Expected percentage metric for card 0")
        }
        if case .percentage(let remWk, _, let resetWk, _) = snap.metrics[1].kind {
            #expect(snap.metrics[1].isPrimary)
            #expect(approxEqual(remWk, 55.0))
            #expect(resetWk != nil)
        } else {
            Issue.record("Expected percentage metric for card 1")
        }
    }

    @Test("Gemini Web parses qpEbW rpcRows and Chinese reset timestamps")
    func geminiWebRpcRowsAndChineseResetParsing() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 0, minute: 10))!

        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "pools": [],
          "rpcRows": [
            {
              "percentUsed": 18,
              "resetEpochSec": 1797959820,
              "windowLabel": "5h_window"
            },
            {
              "percentUsed": 35,
              "resetText": "12月26日 01:17 重置",
              "windowLabel": "weekly_window"
            }
          ],
          "pageText": "Get 5x more usage with AI Ultra"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID(), now: now)
        #expect(snap.status == .ok)
        #expect(snap.planLabel == "AI Pro")
        #expect(snap.metrics.count == 2)

        if case .percentage(let rem5h, _, let reset5h, _) = snap.metrics[0].kind {
            #expect(snap.metrics[0].title == "5 小时额度")
            #expect(approxEqual(rem5h, 82.0))
            #expect(reset5h != nil)
        } else {
            Issue.record("Expected percentage metric for rpcRow 0")
        }

        if case .percentage(let remWk, _, let resetWk, _) = snap.metrics[1].kind {
            #expect(snap.metrics[1].title == "每周额度")
            #expect(snap.metrics[1].isPrimary)
            #expect(approxEqual(remWk, 65.0))
            #expect(resetWk != nil)
        } else {
            Issue.record("Expected percentage metric for rpcRow 1")
        }

        let zhTimeOnly = GeminiProvider.parseResetText("将于 01:17 重置", now: now, timeZone: cal.timeZone)
        #expect(zhTimeOnly != nil)
    }

    @Test("Gemini Web deduplicates duplicate window titles and orders 5h before weekly")
    func geminiWebDeduplicateAndOrderWindows() {
        let json = """
        {
          "url": "https://gemini.google.com/usage",
          "pools": [],
          "rpcRows": [
            {
              "percentUsed": 0,
              "resetEpochSec": 1798350000,
              "windowLabel": "weekly"
            },
            {
              "percentUsed": 5,
              "resetEpochSec": 1797960000,
              "windowLabel": "5h"
            },
            {
              "percentUsed": 12,
              "resetEpochSec": 1797960000,
              "windowLabel": "5h"
            }
          ],
          "pageText": "Get 5x more usage with AI Ultra"
        }
        """.data(using: .utf8)!

        let snap = GeminiProvider.parseWebUsagePayload(data: json, accountId: UUID())
        #expect(snap.status == .ok)
        #expect(snap.metrics.count == 2)
        #expect(snap.metrics[0].title == "5 小时额度")
        #expect(snap.metrics[1].title == "每周额度")
        if case .percentage(let rem5h, _, _, _) = snap.metrics[0].kind {
            #expect(approxEqual(rem5h, 95.0))
            #expect(snap.metrics[0].isPrimary)
        } else {
            Issue.record("Expected percentage metric for 5h")
        }
        if case .percentage(let remWk, _, _, _) = snap.metrics[1].kind {
            #expect(approxEqual(remWk, 100.0))
        } else {
            Issue.record("Expected percentage metric for weekly")
        }
    }

    // MARK: - Preserving Previous Metrics on Failure

    @Test("preservingPreviousMetrics keeps prior quota on error or needsAuth")
    func snapshotPreservesPreviousMetricsOnError() {
        let accountId = UUID()
        let oldTime = Date(timeIntervalSince1970: 1798000000)
        let previous = QuotaSnapshot(
            accountId: accountId,
            fetchedAt: oldTime,
            status: .ok,
            planLabel: "Plus",
            accountEmail: "me@example.com",
            metrics: [
                QuotaMetric(id: "5h", title: "5 小时额度", isPrimary: true, kind: .percentage(remaining: 88, used: 12, resetAt: nil, windowLabel: "5h")),
                QuotaMetric(id: "wk", title: "每周额度", isPrimary: false, kind: .percentage(remaining: 47, used: 53, resetAt: nil, windowLabel: "weekly"))
            ]
        )

        let failedError = QuotaSnapshot(accountId: accountId, fetchedAt: Date(), status: .error("网络超时"))
        let mergedError = failedError.preservingPreviousMetrics(from: previous)
        #expect(mergedError.status == .error("网络超时"))
        #expect(mergedError.metrics == previous.metrics)
        #expect(mergedError.planLabel == "Plus")
        #expect(mergedError.accountEmail == "me@example.com")
        #expect(mergedError.fetchedAt == oldTime)

        let failedAuth = QuotaSnapshot(accountId: accountId, fetchedAt: Date(), status: .needsAuth("需要重新登录"))
        let mergedAuth = failedAuth.preservingPreviousMetrics(from: previous)
        #expect(mergedAuth.status == .needsAuth("需要重新登录"))
        #expect(mergedAuth.metrics.count == 2)
        #expect(mergedAuth.fetchedAt == oldTime)

        // Placeholder status warning must not overwrite real prior metrics
        let placeholderWarn = QuotaSnapshot(
            accountId: accountId,
            fetchedAt: Date(),
            status: .warning("暂未识别到额度"),
            metrics: [QuotaMetric(id: "web_status", title: "网页会话状态", isPrimary: true, kind: .status(label: "已登录", detail: nil))]
        )
        let mergedPlaceholder = placeholderWarn.preservingPreviousMetrics(from: previous)
        #expect(mergedPlaceholder.status == .warning("暂未识别到额度"))
        #expect(mergedPlaceholder.metrics == previous.metrics)
        #expect(mergedPlaceholder.fetchedAt == oldTime)
    }

    @Test("preservingPreviousMetrics replaces prior quota when new fetch succeeds")
    func snapshotReplacesPreviousMetricsOnSuccess() {
        let accountId = UUID()
        let oldTime = Date(timeIntervalSince1970: 1798000000)
        let newTime = Date(timeIntervalSince1970: 1798000300)
        let previous = QuotaSnapshot(
            accountId: accountId,
            fetchedAt: oldTime,
            status: .ok,
            planLabel: "Plus",
            metrics: [
                QuotaMetric(id: "5h", title: "5 小时额度", isPrimary: true, kind: .percentage(remaining: 88, used: 12, resetAt: nil, windowLabel: "5h"))
            ]
        )
        let fresh = QuotaSnapshot(
            accountId: accountId,
            fetchedAt: newTime,
            status: .ok,
            planLabel: "Plus",
            metrics: [
                QuotaMetric(id: "5h", title: "5 小时额度", isPrimary: true, kind: .percentage(remaining: 75, used: 25, resetAt: nil, windowLabel: "5h"))
            ]
        )
        let merged = fresh.preservingPreviousMetrics(from: previous)
        #expect(merged.status == .ok)
        #expect(merged.fetchedAt == newTime)
        if case .percentage(let rem, _, _, _) = merged.metrics[0].kind {
            #expect(approxEqual(rem, 75))
        } else {
            Issue.record("Expected fresh percentage metric")
        }
    }
}
