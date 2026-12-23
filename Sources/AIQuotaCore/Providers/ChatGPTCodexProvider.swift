import Foundation

public struct ChatGPTCodexProvider: QuotaProviderClient {
    public let providerType: ProviderType = .chatgptCodex

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        var accessToken: String?
        var accountId: String?
        var email: String?

        switch account.authMode {
        case .localCLI:
            guard let path = account.effectiveCredentialPath else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("未配置本地 Codex auth.json 路径")
                )
            }
            guard FileManager.default.fileExists(atPath: path) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("未找到 \(path)，请先运行 codex login 或切换为网页登录")
                )
            }
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error("无法读取 \(path)")
                )
            }
            let parsed = Self.parseLocalAuthFile(data: data)
            accessToken = parsed.accessToken
            accountId = parsed.accountId
            email = parsed.email

            if accessToken == nil {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("auth.json 中未包含 access_token（可能是纯 API Key 模式）")
                )
            }

            if let exp = parsed.expiration, exp < Date() {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("本地 Codex 登录态已过期，请运行 codex login 刷新"),
                    accountEmail: email
                )
            }

        case .webLogin:
            accessToken = secret?.webAccessToken
            accountId = secret?.webAccountId
            email = secret?.webEmail
            if accessToken == nil || accessToken?.isEmpty == true {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("尚未登录 ChatGPT 网页版，请点击「网页登录」完成授权")
                )
            }

        case .chromeExtension:
            accessToken = secret?.webAccessToken
            accountId = secret?.webAccountId
            email = secret?.webEmail
            if accessToken == nil || accessToken?.isEmpty == true {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("请在 Chrome 打开 chatgpt.com 并通过插件同步额度")
                )
            }

        case .apiKey:
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("ChatGPT 订阅不支持 API Key 模式，请改用本地 CLI 或网页登录")
            )
        }

        guard let token = accessToken else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("缺少登录凭证"))
        }

        var request = URLRequest(url: URL(string: "https://chatgpt.com/backend-api/wham/usage")!)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let accountId = accountId, !accountId.isEmpty {
            request.setValue(accountId, forHTTPHeaderField: "ChatGPT-Account-Id")
        }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"), accountEmail: email)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                let hint = account.authMode == .localCLI
                    ? "登录态已失效 (HTTP \(http.statusCode))，请运行 codex login 或改用网页登录"
                    : "网页登录态已失效或被拦截 (HTTP \(http.statusCode))，请重新打开网页登录同步"
                return QuotaSnapshot(accountId: account.id, status: .needsAuth(hint), accountEmail: email)
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: data)),
                    accountEmail: email
                )
            }

            return Self.parseWhamUsage(data: data, accountId: account.id, fallbackEmail: email)
        } catch {
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("网络请求失败：\(error.localizedDescription)"),
                accountEmail: email
            )
        }
    }

    public struct LocalAuthInfo: Equatable, Sendable {
        public let accessToken: String?
        public let accountId: String?
        public let email: String?
        public let expiration: Date?
    }

    public static func parseLocalAuthFile(data: Data) -> LocalAuthInfo {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return LocalAuthInfo(accessToken: nil, accountId: nil, email: nil, expiration: nil)
        }

        let tokens = json["tokens"] as? [String: Any]
        let accessToken = (tokens?["access_token"] as? String) ?? (json["access_token"] as? String)
        var accountId = (tokens?["account_id"] as? String) ?? (json["account_id"] as? String)
        let idToken = (tokens?["id_token"] as? String) ?? (json["id_token"] as? String)

        var email: String?
        var expiration: Date?

        if let idToken = idToken, let claims = JWTDecoder.decode(idToken) {
            email = claims.email
            if accountId == nil {
                accountId = claims.chatGPTAccountId
            }
        }
        if let accessToken = accessToken, let claims = JWTDecoder.decode(accessToken) {
            expiration = claims.expiration
            if email == nil { email = claims.email }
            if accountId == nil { accountId = claims.chatGPTAccountId }
        }

        return LocalAuthInfo(accessToken: accessToken, accountId: accountId, email: email, expiration: expiration)
    }

    public static func parseWhamUsage(
        data: Data,
        accountId: UUID,
        fallbackEmail: String? = nil,
        now: Date = Date()
    ) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .error("返回数据不是有效的 JSON"),
                accountEmail: fallbackEmail
            )
        }

        let planRaw = (json["plan_type"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let planLabel = formatPlanLabel(planRaw)
        let email = (json["email"] as? String) ?? fallbackEmail

        var metrics: [QuotaMetric] = []

        if let rateLimit = json["rate_limit"] as? [String: Any] {
            if let primary = rateLimit["primary_window"] as? [String: Any],
               let metric = makeWindowMetric(primary, id: "primary_window", defaultTitle: "主要额度", isPrimary: true, now: now) {
                metrics.append(metric)
            }
            if let secondary = rateLimit["secondary_window"] as? [String: Any],
               let metric = makeWindowMetric(secondary, id: "secondary_window", defaultTitle: "次要额度", isPrimary: metrics.isEmpty, now: now) {
                metrics.append(metric)
            }
        }

        if let codeReview = json["code_review_rate_limit"] as? [String: Any],
           let primary = codeReview["primary_window"] as? [String: Any],
           let metric = makeWindowMetric(primary, id: "code_review_window", defaultTitle: "代码审查", isPrimary: false, now: now) {
            metrics.append(metric)
        }

        if let credits = json["credits"] as? [String: Any] {
            let unlimited = (credits["unlimited"] as? Bool) ?? false
            let hasCredits = (credits["has_credits"] as? Bool) ?? false
            let balance = ProviderNetworkHelper.parseFlexibleDouble(credits["balance"])

            if unlimited {
                metrics.append(QuotaMetric(
                    id: "credits",
                    title: "额外点数",
                    isPrimary: metrics.isEmpty,
                    kind: .status(label: "无限", detail: "当前套餐含无限额度")
                ))
            } else if hasCredits, let balance = balance {
                metrics.append(QuotaMetric(
                    id: "credits",
                    title: "额外点数余额",
                    isPrimary: metrics.isEmpty,
                    kind: .currency(remaining: balance, used: nil, total: nil, currency: "USD", subtitle: "超出窗口限额后抵扣")
                ))
            }
        }

        if let limitReached = (json["rate_limit"] as? [String: Any])?["limit_reached"] as? Bool, limitReached {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .warning("已触达当前窗口使用上限，请等待重置"),
                planLabel: planLabel,
                accountEmail: email,
                metrics: metrics
            )
        }

        if metrics.isEmpty {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .warning("已连接账号，但暂未返回额度窗口数据"),
                planLabel: planLabel,
                accountEmail: email,
                metrics: [QuotaMetric(id: "empty", title: "状态", isPrimary: true, kind: .status(label: "已连接", detail: "暂无限额信息"))]
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: .ok,
            planLabel: planLabel,
            accountEmail: email,
            metrics: metrics
        )
    }

    private static func makeWindowMetric(
        _ window: [String: Any],
        id: String,
        defaultTitle: String,
        isPrimary: Bool,
        now: Date
    ) -> QuotaMetric? {
        guard let usedPercent = ProviderNetworkHelper.parseFlexibleDouble(window["used_percent"]) else {
            return nil
        }
        let clampedUsed = max(0, min(100, usedPercent))
        let remaining = max(0, min(100, 100 - clampedUsed))

        let windowSeconds = ProviderNetworkHelper.parseFlexibleDouble(window["limit_window_seconds"]).map { Int($0) }
        let title = id == "code_review_window"
            ? "代码审查 (\(QuotaFormatter.formatWindowLabel(seconds: windowSeconds)))"
            : QuotaFormatter.formatWindowLabel(seconds: windowSeconds)

        var resetAt: Date?
        if let resetEpoch = ProviderNetworkHelper.parseFlexibleDouble(window["reset_at"]) {
            resetAt = Date(timeIntervalSince1970: resetEpoch)
        } else if let resetAfter = ProviderNetworkHelper.parseFlexibleDouble(window["reset_after_seconds"]) {
            resetAt = now.addingTimeInterval(resetAfter)
        }

        return QuotaMetric(
            id: id,
            title: title.isEmpty ? defaultTitle : title,
            isPrimary: isPrimary,
            kind: .percentage(remaining: remaining, used: clampedUsed, resetAt: resetAt, windowLabel: title)
        )
    }

    private static func formatPlanLabel(_ raw: String?) -> String? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "plus": return "Plus"
        case "pro": return "Pro"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "free": return "Free"
        case "go": return "Go"
        default: return raw.capitalized
        }
    }
}
