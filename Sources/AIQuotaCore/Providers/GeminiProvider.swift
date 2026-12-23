import Foundation

public struct GeminiProvider: QuotaProviderClient {
    public let providerType: ProviderType = .gemini

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        switch account.authMode {
        case .chromeExtension:
            return QuotaSnapshot(
                accountId: account.id,
                status: .needsAuth("请先在 Chrome 加载插件并打开 gemini.google.com/usage 同步（点击下方「在 Chrome 打开」）")
            )
        case .webLogin:
            return QuotaSnapshot(
                accountId: account.id,
                status: .needsAuth("尚未登录 Gemini 网页版，请点击「网页登录」或改用「在 Chrome 打开」")
            )
        case .apiKey:
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("Gemini 订阅不支持 API Key 模式，请改用本地 CLI 或网页登录")
            )
        case .localCLI:
            break
        }

        guard let path = account.effectiveCredentialPath else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("未配置 oauth_creds.json 路径"))
        }
        guard FileManager.default.fileExists(atPath: path) else {
            return QuotaSnapshot(
                accountId: account.id,
                status: .needsAuth("未找到 \(path)。可安装并登录 Gemini CLI，或切换为「内置网页登录」。")
            )
        }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
            return QuotaSnapshot(accountId: account.id, status: .error("无法读取 \(path)"))
        }

        let creds = Self.parseOAuthCredsFile(data: data)
        guard let accessToken = creds.accessToken, !accessToken.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("oauth_creds.json 中未包含 access_token"))
        }

        if let expiry = creds.expiryDate, expiry < Date() {
            return QuotaSnapshot(
                accountId: account.id,
                status: .needsAuth("Gemini CLI 登录态已过期，请在终端运行 gemini 刷新登录态"),
                accountEmail: creds.email
            )
        }

        // Step 1: Resolve project & plan via loadCodeAssist
        var projectId: String?
        var planLabel: String?

        var loadReq = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!)
        loadReq.httpMethod = "POST"
        loadReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        loadReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        loadReq.httpBody = #"{"metadata":{"ideType":"IDE_UNSPECIFIED","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.data(using: .utf8)

        if let (loadData, loadResp) = try? await session.data(for: loadReq),
           let http = loadResp as? HTTPURLResponse,
           (200...299).contains(http.statusCode),
           let json = (try? JSONSerialization.jsonObject(with: loadData)) as? [String: Any] {
            if let proj = json["cloudaicompanionProject"] as? String {
                projectId = proj
            } else if let projObj = json["cloudaicompanionProject"] as? [String: Any],
                      let projId = projObj["id"] as? String {
                projectId = projId
            }
            if let paidTier = json["paidTier"] as? [String: Any], let name = paidTier["name"] as? String {
                planLabel = name
            } else if let currentTier = json["currentTier"] as? [String: Any], let name = currentTier["name"] as? String {
                planLabel = name
            }
        }

        // Step 2: Query retrieveUserQuota
        var quotaReq = URLRequest(url: URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota")!)
        quotaReq.httpMethod = "POST"
        quotaReq.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        quotaReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let bodyObj: [String: Any] = projectId.map { ["project": $0] } ?? [:]
        quotaReq.httpBody = try? JSONSerialization.data(withJSONObject: bodyObj)

        do {
            let (quotaData, quotaResp) = try await session.data(for: quotaReq)
            guard let http = quotaResp as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"), planLabel: planLabel, accountEmail: creds.email)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("Gemini 登录态已失效 (HTTP \(http.statusCode))，请在终端运行 gemini 重新登录"),
                    planLabel: planLabel,
                    accountEmail: creds.email
                )
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: quotaData)),
                    planLabel: planLabel,
                    accountEmail: creds.email
                )
            }

            return Self.parseRetrieveUserQuota(
                data: quotaData,
                accountId: account.id,
                planLabel: planLabel,
                email: creds.email
            )
        } catch {
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("网络请求失败：\(error.localizedDescription)"),
                planLabel: planLabel,
                accountEmail: creds.email
            )
        }
    }

    public struct OAuthCredsInfo: Equatable, Sendable {
        public let accessToken: String?
        public let email: String?
        public let expiryDate: Date?
    }

    public static func parseOAuthCredsFile(data: Data) -> OAuthCredsInfo {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return OAuthCredsInfo(accessToken: nil, email: nil, expiryDate: nil)
        }
        let accessToken = json["access_token"] as? String
        var email: String?
        if let idToken = json["id_token"] as? String, let claims = JWTDecoder.decode(idToken) {
            email = claims.email
        }

        var expiry: Date?
        if let rawExpiry = ProviderNetworkHelper.parseFlexibleDouble(json["expiry_date"]) {
            // Support both milliseconds (> 1e12) and seconds
            let seconds = rawExpiry > 1_000_000_000_000 ? rawExpiry / 1000.0 : rawExpiry
            expiry = Date(timeIntervalSince1970: seconds)
        }
        return OAuthCredsInfo(accessToken: accessToken, email: email, expiryDate: expiry)
    }

    public static func parseRetrieveUserQuota(
        data: Data,
        accountId: UUID,
        planLabel: String? = nil,
        email: String? = nil,
        now: Date = Date()
    ) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .error("Gemini 返回数据不是有效的 JSON"),
                planLabel: planLabel,
                accountEmail: email
            )
        }

        guard let buckets = json["buckets"] as? [[String: Any]], !buckets.isEmpty else {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .warning("暂未返回 Gemini 额度分桶信息"),
                planLabel: planLabel,
                accountEmail: email,
                metrics: [QuotaMetric(id: "empty", title: "状态", isPrimary: true, kind: .status(label: "已连接", detail: "无分桶数据"))]
            )
        }

        struct BucketEntry {
            let modelId: String
            let remainingFraction: Double
            let resetAt: Date?
        }

        var entries: [BucketEntry] = []
        for bucket in buckets {
            guard let modelId = bucket["modelId"] as? String else { continue }
            let fraction = ProviderNetworkHelper.parseFlexibleDouble(bucket["remainingFraction"]) ?? 1.0
            let clamped = max(0.0, min(1.0, fraction))
            let resetAt = ProviderNetworkHelper.parseISO8601Date(bucket["resetTime"] as? String)
            entries.append(BucketEntry(modelId: modelId, remainingFraction: clamped, resetAt: resetAt))
        }

        // Deduplicate by keeping the lowest remaining fraction per model family/id
        var bestByModel: [String: BucketEntry] = [:]
        for entry in entries {
            if let existing = bestByModel[entry.modelId] {
                if entry.remainingFraction < existing.remainingFraction {
                    bestByModel[entry.modelId] = entry
                }
            } else {
                bestByModel[entry.modelId] = entry
            }
        }

        let sorted = bestByModel.values.sorted { lhs, rhs in
            if lhs.remainingFraction != rhs.remainingFraction {
                return lhs.remainingFraction < rhs.remainingFraction
            }
            return lhs.modelId < rhs.modelId
        }

        let displayEntries = Array(sorted.prefix(6))
        let metrics: [QuotaMetric] = displayEntries.enumerated().map { index, entry in
            let remaining = entry.remainingFraction * 100.0
            let used = max(0, 100.0 - remaining)
            return QuotaMetric(
                id: "bucket_\(entry.modelId)",
                title: friendlyModelName(entry.modelId),
                isPrimary: index == 0,
                kind: .percentage(remaining: remaining, used: used, resetAt: entry.resetAt, windowLabel: entry.modelId)
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: .ok,
            planLabel: planLabel ?? "Google AI",
            accountEmail: email,
            metrics: metrics
        )
    }

    private static func friendlyModelName(_ modelId: String) -> String {
        let lower = modelId.lowercased()
        if lower == "gemini-pro" || lower.contains("2.5-pro") {
            return modelId.replacingOccurrences(of: "gemini-", with: "Gemini ").replacingOccurrences(of: "-", with: " ")
        }
        return modelId
            .replacingOccurrences(of: "gemini-", with: "Gemini ")
            .replacingOccurrences(of: "models/", with: "")
    }

    // MARK: - Gemini Web (gemini.google.com/usage) Parser

    public static func parseWebUsagePayload(
        data: Data,
        accountId: UUID,
        now: Date = Date()
    ) -> QuotaSnapshot {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .error("Gemini 网页返回的数据格式无效")
            )
        }

        let urlStr = (root["url"] as? String) ?? ""
        let pageText = (root["pageText"] as? String) ?? ""
        let explicitPlan = (root["plan"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var email = (root["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        if (email == nil || email?.isEmpty == true),
           let emailRegex = try? NSRegularExpression(pattern: #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#),
           let match = emailRegex.firstMatch(in: pageText, range: NSRange(pageText.startIndex..., in: pageText)),
           let range = Range(match.range, in: pageText) {
            email = String(pageText[range])
        }

        var planLabel = explicitPlan.flatMap { $0.isEmpty ? nil : $0 }
        if planLabel == nil {
            if pageText.localizedCaseInsensitiveContains("Get 5x more usage with AI Ultra")
                || pageText.localizedCaseInsensitiveContains("Google AI Pro")
                || pageText.localizedCaseInsensitiveContains("Gemini Advanced") {
                planLabel = "AI Pro"
            } else if pageText.localizedCaseInsensitiveContains("Google AI Ultra") {
                planLabel = "AI Ultra"
            } else if pageText.localizedCaseInsensitiveContains("Google AI Plus") {
                planLabel = "AI Plus"
            } else {
                planLabel = "Gemini Web"
            }
        }

        // Redirected to Google login
        if urlStr.localizedCaseInsensitiveContains("accounts.google.com") {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .needsAuth("请先在网页中登录 Google 账号，登录完成后点击「同步网页额度」"),
                planLabel: planLabel,
                accountEmail: email
            )
        }

        var metrics: [QuotaMetric] = []

        // Priority 1: UsagePageQuery pools (getUsageInfo.pools[])
        if let pools = root["pools"] as? [[String: Any]], !pools.isEmpty {
            for (idx, pool) in pools.enumerated() {
                guard let pctUsed = ProviderNetworkHelper.parseFlexibleDouble(pool["percentageUsed"])
                        ?? ProviderNetworkHelper.parseFlexibleDouble(pool["percentage_used"]) else {
                    continue
                }
                let poolType = (pool["poolType"] as? String) ?? (pool["pool_type"] as? String) ?? "pool_\(idx)"
                let gxu = pool["gxu"] as? [String: Any]
                let resetStr = (gxu?["windowRefreshesAt"] as? String)
                    ?? (pool["windowRefreshesAt"] as? String)
                    ?? (pool["resetTime"] as? String)
                    ?? (pool["reset_time"] as? String)
                let resetAt = ProviderNetworkHelper.parseISO8601Date(resetStr)
                let clampedUsed = max(0, min(100, pctUsed))
                let remaining = max(0, min(100, 100 - clampedUsed))
                let title = friendlyPoolTitle(poolType)

                metrics.append(QuotaMetric(
                    id: "web_pool_\(poolType.lowercased())",
                    title: title,
                    isPrimary: false,
                    kind: .percentage(remaining: remaining, used: clampedUsed, resetAt: resetAt, windowLabel: poolType)
                ))
            }
        }

        // Priority 2: Structured cards extracted from DOM (Chrome extension / WebView)
        if metrics.isEmpty, let cards = root["cards"] as? [[String: Any]], !cards.isEmpty {
            for (idx, card) in cards.enumerated() {
                let rawTitle = (card["title"] as? String) ?? ""
                let resetText = (card["resetText"] as? String) ?? ""
                let pctUsedOpt = ProviderNetworkHelper.parseFlexibleDouble(card["percentUsed"])
                    ?? ProviderNetworkHelper.parseFlexibleDouble(card["percentageUsed"])
                let pctRemOpt = ProviderNetworkHelper.parseFlexibleDouble(card["percentRemaining"])
                    ?? ProviderNetworkHelper.parseFlexibleDouble(card["remainingPercent"])

                let remaining: Double
                let used: Double
                if let usedVal = pctUsedOpt {
                    used = max(0, min(100, usedVal))
                    remaining = max(0, min(100, 100 - used))
                } else if let remVal = pctRemOpt {
                    remaining = max(0, min(100, remVal))
                    used = max(0, min(100, 100 - remaining))
                } else {
                    continue
                }

                let title = inferWindowTitle(from: rawTitle, fallbackIndex: idx)
                let resetAt = resetText.isEmpty ? nil : Self.parseResetText(resetText, now: now)
                metrics.append(QuotaMetric(
                    id: "web_card_\(idx)",
                    title: title,
                    isPrimary: false,
                    kind: .percentage(remaining: remaining, used: used, resetAt: resetAt, windowLabel: rawTitle)
                ))
            }
        }

        // Priority 3: batchexecute qpEbW RPC rows
        if metrics.isEmpty, let rpcRows = root["rpcRows"] as? [[String: Any]], !rpcRows.isEmpty {
            for (idx, row) in rpcRows.enumerated() {
                guard let pctUsed = ProviderNetworkHelper.parseFlexibleDouble(row["percentUsed"])
                        ?? ProviderNetworkHelper.parseFlexibleDouble(row["percentageUsed"]) else {
                    continue
                }
                let windowLabel = (row["windowLabel"] as? String) ?? (row["label"] as? String) ?? "window_\(idx)"
                let resetEpoch = ProviderNetworkHelper.parseFlexibleDouble(row["resetEpochSec"])
                let resetText = (row["resetText"] as? String) ?? ""
                let resetAt: Date?
                if let epoch = resetEpoch, epoch > 1 {
                    resetAt = Date(timeIntervalSince1970: epoch)
                } else if !resetText.isEmpty {
                    resetAt = Self.parseResetText(resetText, now: now)
                } else {
                    resetAt = nil
                }
                let clampedUsed = max(0, min(100, pctUsed))
                let remaining = max(0, min(100, 100 - clampedUsed))

                metrics.append(QuotaMetric(
                    id: "web_rpc_\(idx)",
                    title: friendlyPoolTitle(windowLabel),
                    isPrimary: false,
                    kind: .percentage(remaining: remaining, used: clampedUsed, resetAt: resetAt, windowLabel: windowLabel)
                ))
            }
        }

        // Priority 3: DOM [role="progressbar"] elements
        if metrics.isEmpty, let bars = root["progressbars"] as? [[String: Any]], !bars.isEmpty {
            for (idx, bar) in bars.enumerated() {
                guard let valNow = ProviderNetworkHelper.parseFlexibleDouble(bar["valueNow"]) else { continue }
                let valMax = ProviderNetworkHelper.parseFlexibleDouble(bar["valueMax"]) ?? 100.0
                guard valMax > 0 else { continue }
                let pct = max(0, min(100, (valNow / valMax) * 100.0))

                let label = (bar["label"] as? String) ?? ""
                let contextText = (bar["contextText"] as? String) ?? ""
                let combined = "\(label) \(contextText)"
                let isRemainingFlag = (bar["isRemaining"] as? Bool)
                    ?? (combined.localizedCaseInsensitiveContains("remaining") || combined.contains("剩余") || combined.contains("可用"))

                let remaining = isRemainingFlag ? pct : max(0, min(100, 100 - pct))
                let used = max(0, min(100, 100 - remaining))
                let title = inferWindowTitle(from: combined, fallbackIndex: idx)

                metrics.append(QuotaMetric(
                    id: "web_bar_\(idx)",
                    title: title,
                    isPrimary: false,
                    kind: .percentage(remaining: remaining, used: used, resetAt: nil, windowLabel: title)
                ))
            }
        }

        // Priority 4: Bilingual pageText fallback for percentages & reset times
        if metrics.isEmpty && !pageText.isEmpty {
            metrics.append(contentsOf: extractPercentageMetrics(from: pageText, now: now))
        }

        // Optional AI credits extraction (can complement or stand alone)
        if let creditMetric = extractAICreditsMetric(from: pageText) {
            metrics.append(creditMetric)
        }

        // Deduplicate percentage metrics by title and keep consistent ordering (5h before weekly)
        var deduped: [QuotaMetric] = []
        var seenPctTitles = Set<String>()
        for metric in metrics {
            if case .percentage = metric.kind {
                if seenPctTitles.contains(metric.title) { continue }
                seenPctTitles.insert(metric.title)
            }
            deduped.append(metric)
        }
        metrics = deduped.sorted { lhs, rhs in
            func rank(_ m: QuotaMetric) -> Int {
                switch m.title {
                case "5 小时额度": return 0
                case "每周额度": return 1
                default:
                    if case .percentage = m.kind { return 2 }
                    return 3
                }
            }
            return rank(lhs) < rank(rhs)
        }

        // Mark lowest percentage metric as primary
        if !metrics.isEmpty {
            var bestIdx: Int?
            var lowestRemaining = Double.greatestFiniteMagnitude
            for (idx, m) in metrics.enumerated() {
                if case .percentage(let rem, _, _, _) = m.kind, rem < lowestRemaining {
                    lowestRemaining = rem
                    bestIdx = idx
                }
            }
            let primaryIdx = bestIdx ?? 0
            for idx in metrics.indices {
                metrics[idx].isPrimary = (idx == primaryIdx)
            }

            let hasPercentage = metrics.contains {
                if case .percentage = $0.kind { return true }
                return false
            }
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: hasPercentage ? .ok : .warning("已同步网页状态，暂未检测到百分比进度条（可在「用量限额」页刷新重试）"),
                planLabel: planLabel,
                accountEmail: email,
                metrics: metrics
            )
        }

        // Check if text hints sign-in (avoid false-positive "已登录" on login pages)
        let hasUsageIndicators = pageText.localizedCaseInsensitiveContains("Usage limits")
            || pageText.localizedCaseInsensitiveContains("Current usage")
            || pageText.localizedCaseInsensitiveContains("Weekly limit")
            || pageText.contains("当前用量")
            || pageText.contains("每周限额")
        if (pageText.localizedCaseInsensitiveContains("Sign in") || pageText.contains("登录")) && !hasUsageIndicators {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .needsAuth("请先在网页或 Chrome 中登录 Google 账号，登录后同步额度"),
                planLabel: planLabel,
                accountEmail: email
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: .warning("已打开 Gemini 页面，但暂未识别到 5 小时 / 每周额度。请切换到「用量限额」页（gemini.google.com/usage）等待加载完成再同步。"),
            planLabel: planLabel,
            accountEmail: email,
            metrics: [
                QuotaMetric(
                    id: "web_status",
                    title: "网页会话状态",
                    isPrimary: true,
                    kind: .status(label: "已登录", detail: "请打开 gemini.google.com/usage 页面后重试同步")
                )
            ]
        )
    }

    private static func friendlyPoolTitle(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("five_hour") || lower.contains("5h") || lower.contains("5-hour") || lower.contains("5 hour") || lower.contains("5 小时") || lower.contains("5小时") {
            return "5 小时额度"
        }
        if lower.contains("weekly") || lower.contains("week") || lower.contains("7d") || lower.contains("每周") {
            return "每周额度"
        }
        if lower.contains("daily") || lower.contains("24h") || lower.contains("每日") {
            return "每日额度"
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func inferWindowTitle(from text: String, fallbackIndex: Int) -> String {
        let lower = text.lowercased()
        if lower.contains("current usage") || lower.contains("5-hour") || lower.contains("5 hour") || lower.contains("5h") || text.contains("当前用量") || text.contains("当前使用") || text.contains("5 小时") || text.contains("5小时") || text.contains("五小时") {
            return "5 小时额度"
        }
        if lower.contains("weekly") || lower.contains("week") || lower.contains("7-day") || text.contains("每周") || text.contains("周限额") {
            return "每周额度"
        }
        return fallbackIndex == 0 ? "5 小时额度" : (fallbackIndex == 1 ? "每周额度" : "额度 #\(fallbackIndex + 1)")
    }

    private static func extractPercentageMetrics(from text: String, now: Date) -> [QuotaMetric] {
        var results: [QuotaMetric] = []
        let patterns: [(id: String, title: String, regex: String, isRemaining: Bool)] = [
            // Cross-newline matchers for real gemini.google.com/usage card layout
            ("text_cur_used", "5 小时额度", #"(?:current\s+usage|当前用量|当前使用|5[\s\-]*(?:hour|小时)|五小时)[\s\S]{0,160}?(\d{1,3}(?:\.\d+)?)\s*%\s*(?:used|已用|已使用)"#, false),
            ("text_cur_rem", "5 小时额度", #"(?:current\s+usage|当前用量|当前使用|5[\s\-]*(?:hour|小时)|五小时)[\s\S]{0,160}?(\d{1,3}(?:\.\d+)?)\s*%\s*(?:remaining|left|剩余|可用)"#, true),
            ("text_wk_used", "每周额度", #"(?:weekly\s+limit|weekly|7[\s\-]*day|每周限额|每周|周限额)[\s\S]{0,160}?(\d{1,3}(?:\.\d+)?)\s*%\s*(?:used|已用|已使用)"#, false),
            ("text_wk_rem", "每周额度", #"(?:weekly\s+limit|weekly|7[\s\-]*day|每周限额|每周|周限额)[\s\S]{0,160}?(\d{1,3}(?:\.\d+)?)\s*%\s*(?:remaining|left|剩余|可用)"#, true),
            ("text_cur_zh_used", "5 小时额度", #"(?:已用|已使用)\s*(\d{1,3}(?:\.\d+)?)\s*%[\s\S]{0,40}?(?:current\s+usage|当前用量|5[\s\-]*(?:hour|小时)|五小时)"#, false),
            ("text_wk_zh_used", "每周额度", #"(?:已用|已使用)\s*(\d{1,3}(?:\.\d+)?)\s*%[\s\S]{0,40}?(?:weekly|每周|周限额)"#, false)
        ]

        let sectionResetRegex = try? NSRegularExpression(
            pattern: #"(?:current\s+usage|当前用量|5[\s\-]*(?:hour|小时)|weekly\s+limit|weekly|每周限额|每周)[\s\S]{0,180}?(Resets[^\n\r]{1,60})"#,
            options: [.caseInsensitive]
        )

        var seenTitles = Set<String>()
        for entry in patterns {
            if seenTitles.contains(entry.title) { continue }
            guard let regex = try? NSRegularExpression(pattern: entry.regex, options: [.caseInsensitive]),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text),
                  let val = Double(text[range]) else {
                continue
            }
            let clamped = max(0, min(100, val))
            let remaining = entry.isRemaining ? clamped : max(0, min(100, 100 - clamped))
            let used = max(0, min(100, 100 - remaining))
            seenTitles.insert(entry.title)

            // Look for a nearby "Resets ..." text around the match
            var resetAt: Date? = nil
            if let matchFullRange = Range(match.range, in: text) {
                let snippet = String(text[matchFullRange])
                resetAt = parseResetText(snippet, now: now)
                if resetAt == nil {
                    let tailStart = matchFullRange.lowerBound
                    let tailEnd = text.index(matchFullRange.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
                    let tail = String(text[tailStart..<tailEnd])
                    if let rr = sectionResetRegex,
                       let rm = rr.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)),
                       let rRange = Range(rm.range(at: 1), in: tail) {
                        resetAt = parseResetText(String(tail[rRange]), now: now)
                    } else {
                        resetAt = parseResetText(tail, now: now)
                    }
                }
            }

            results.append(QuotaMetric(
                id: entry.id,
                title: entry.title,
                isPrimary: false,
                kind: .percentage(remaining: remaining, used: used, resetAt: resetAt, windowLabel: entry.title)
            ))
        }
        return results
    }

    public static func parseResetText(_ text: String, now: Date = Date(), timeZone: TimeZone = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. ISO8601
        if let iso = ProviderNetworkHelper.parseISO8601Date(trimmed) {
            return iso
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        // 2. "Resets in 3 hours, 28 minutes" / "3 hr 28 min"
        if let relRegex = try? NSRegularExpression(
            pattern: #"resets?\s+in\s+(?:(\d+)\s*(?:days?|d)\s*,?\s*)?(?:(\d+)\s*(?:hours?|hrs?|h)\s*,?\s*)?(?:(\d+)\s*(?:minutes?|mins?|m))?"#,
            options: [.caseInsensitive]
        ),
           let m = relRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) {
            let d = Range(m.range(at: 1), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0
            let h = Range(m.range(at: 2), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0
            let minVal = Range(m.range(at: 3), in: trimmed).flatMap { Int(trimmed[$0]) } ?? 0
            let totalSec = d * 86400 + h * 3600 + minVal * 60
            if totalSec > 0 {
                return now.addingTimeInterval(TimeInterval(totalSec))
            }
        }

        // 3. "Resets Dec 23 at 1:17 AM" / "Resets Dec 23, 1:17 AM"
        if let mdRegex = try? NSRegularExpression(
            pattern: #"resets?\s+([A-Za-z]{3,9})\s+(\d{1,2})(?:\s+at\s+|\s*,\s*)(\d{1,2}):(\d{2})\s*(AM|PM)?"#,
            options: [.caseInsensitive]
        ),
           let m = mdRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let monRange = Range(m.range(at: 1), in: trimmed),
           let dayRange = Range(m.range(at: 2), in: trimmed),
           let hrRange = Range(m.range(at: 3), in: trimmed),
           let minRange = Range(m.range(at: 4), in: trimmed),
           let day = Int(trimmed[dayRange]),
           var hour = Int(trimmed[hrRange]),
           let minute = Int(trimmed[minRange]) {
            let monthStr = String(trimmed[monRange]).lowercased().prefix(3)
            let months: [String: Int] = [
                "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12
            ]
            if let month = months[String(monthStr)] {
                if let ampmRange = Range(m.range(at: 5), in: trimmed) {
                    let ampm = trimmed[ampmRange].uppercased()
                    if ampm == "PM" && hour < 12 { hour += 12 }
                    if ampm == "AM" && hour == 12 { hour = 0 }
                }
                let currentYear = calendar.component(.year, from: now)
                var comps = DateComponents(year: currentYear, month: month, day: day, hour: hour, minute: minute)
                if var candidate = calendar.date(from: comps) {
                    // Handle Dec -> Jan year wrap
                    if candidate < now.addingTimeInterval(-86400 * 30) {
                        comps.year = currentYear + 1
                        candidate = calendar.date(from: comps) ?? candidate
                    }
                    return candidate
                }
            }
        }

        // 4. "Resets at 1:17 AM" / "Resets at 13:17"
        if let tRegex = try? NSRegularExpression(
            pattern: #"resets?\s+(?:at\s+)?(\d{1,2}):(\d{2})\s*(AM|PM)?"#,
            options: [.caseInsensitive]
        ),
           let m = tRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let hrRange = Range(m.range(at: 1), in: trimmed),
           let minRange = Range(m.range(at: 2), in: trimmed),
           var hour = Int(trimmed[hrRange]),
           let minute = Int(trimmed[minRange]) {
            if let ampmRange = Range(m.range(at: 3), in: trimmed) {
                let ampm = trimmed[ampmRange].uppercased()
                if ampm == "PM" && hour < 12 { hour += 12 }
                if ampm == "AM" && hour == 12 { hour = 0 }
            }
            var comps = calendar.dateComponents([.year, .month, .day], from: now)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            if let candidate = calendar.date(from: comps) {
                return candidate < now ? calendar.date(byAdding: .day, value: 1, to: candidate) : candidate
            }
        }

        // 5. Chinese date+time: "12月23日 01:17 重置" / "将于 12月23日 01:17 重置"
        if let zhMdRegex = try? NSRegularExpression(
            pattern: #"(\d{1,2})\s*月\s*(\d{1,2})\s*日[^\d]{0,8}(\d{1,2}):(\d{2})[^\n\r]{0,10}?重置"#,
            options: []
        ),
           let m = zhMdRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let monRange = Range(m.range(at: 1), in: trimmed),
           let dayRange = Range(m.range(at: 2), in: trimmed),
           let hrRange = Range(m.range(at: 3), in: trimmed),
           let minRange = Range(m.range(at: 4), in: trimmed),
           let month = Int(trimmed[monRange]),
           let day = Int(trimmed[dayRange]),
           let hour = Int(trimmed[hrRange]),
           let minute = Int(trimmed[minRange]) {
            let currentYear = calendar.component(.year, from: now)
            var comps = DateComponents(year: currentYear, month: month, day: day, hour: hour, minute: minute)
            if var candidate = calendar.date(from: comps) {
                if candidate < now.addingTimeInterval(-86400 * 30) {
                    comps.year = currentYear + 1
                    candidate = calendar.date(from: comps) ?? candidate
                }
                return candidate
            }
        }

        // 6. Chinese time-only: "将于 01:17 重置" / "01:17 重置"
        if let zhTimeRegex = try? NSRegularExpression(
            pattern: #"(?:将于|在)?\s*(\d{1,2}):(\d{2})\s*重置"#,
            options: []
        ),
           let m = zhTimeRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let hrRange = Range(m.range(at: 1), in: trimmed),
           let minRange = Range(m.range(at: 2), in: trimmed),
           let hour = Int(trimmed[hrRange]),
           let minute = Int(trimmed[minRange]) {
            var comps = calendar.dateComponents([.year, .month, .day], from: now)
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            if let candidate = calendar.date(from: comps) {
                return candidate < now ? calendar.date(byAdding: .day, value: 1, to: candidate) : candidate
            }
        }

        return nil
    }

    private static func extractAICreditsMetric(from text: String) -> QuotaMetric? {
        let creditPatterns = [
            #"([\d,]+)\s*(?:AI credits|AI 点数|credits remaining|剩余点数)"#,
            #"(?:剩余|remaining)\s*([\d,]+)\s*(?:AI credits|credits|点数)"#
        ]
        for pattern in creditPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
               let r = Range(match.range(at: 1), in: text) {
                let countStr = String(text[r])
                return QuotaMetric(
                    id: "ai_credits",
                    title: "AI 点数",
                    isPrimary: false,
                    kind: .status(label: "\(countStr) 点", detail: "已从网页提取")
                )
            }
        }
        return nil
    }
}
