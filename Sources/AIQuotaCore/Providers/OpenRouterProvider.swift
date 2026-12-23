import Foundation

public struct OpenRouterProvider: QuotaProviderClient {
    public let providerType: ProviderType = .openRouter

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard let apiKey = secret?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("请先填写 OpenRouter API Key"))
        }

        // First try /api/v1/credits (total account balance)
        var creditsReq = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/credits")!)
        creditsReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (creditsData, creditsResp) = try await session.data(for: creditsReq)
            if let http = creditsResp as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let parsed = Self.parseCredits(data: creditsData, accountId: account.id) {
                return parsed
            }
            if let http = creditsResp as? HTTPURLResponse, http.statusCode == 401 {
                return QuotaSnapshot(accountId: account.id, status: .needsAuth("OpenRouter API Key 无效 (HTTP 401)"))
            }
        } catch {
            // Fall through to /key attempt
        }

        // Fallback to /api/v1/key (standard API key scoped limit)
        var keyReq = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        keyReq.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (keyData, keyResp) = try await session.data(for: keyReq)
            guard let http = keyResp as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"))
            }
            if http.statusCode == 401 {
                return QuotaSnapshot(accountId: account.id, status: .needsAuth("OpenRouter API Key 无效 (HTTP 401)"))
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: keyData))
                )
            }
            return Self.parseKeyInfo(data: keyData, accountId: account.id)
        } catch {
            return QuotaSnapshot(accountId: account.id, status: .error("网络请求失败：\(error.localizedDescription)"))
        }
    }

    public static func parseCredits(data: Data, accountId: UUID, now: Date = Date()) -> QuotaSnapshot? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dataObj = json["data"] as? [String: Any],
              let totalCredits = ProviderNetworkHelper.parseFlexibleDouble(dataObj["total_credits"]),
              let totalUsage = ProviderNetworkHelper.parseFlexibleDouble(dataObj["total_usage"]) else {
            return nil
        }

        let remaining = totalCredits - totalUsage
        let subtitle = "总充值 \(QuotaFormatter.formatCurrency(totalCredits, currency: "USD")) · 已用 \(QuotaFormatter.formatCurrency(totalUsage, currency: "USD"))"

        var metrics: [QuotaMetric] = [
            QuotaMetric(
                id: "balance",
                title: "账户剩余额度",
                isPrimary: true,
                kind: .currency(remaining: remaining, used: totalUsage, total: totalCredits, currency: "USD", subtitle: subtitle)
            )
        ]

        if totalCredits > 0 {
            let remPct = max(0, min(100, (remaining / totalCredits) * 100.0))
            metrics.append(
                QuotaMetric(
                    id: "balance_pct",
                    title: "剩余比例",
                    isPrimary: false,
                    kind: .percentage(remaining: remPct, used: 100 - remPct, resetAt: nil, windowLabel: nil)
                )
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: remaining <= 0 ? .warning("账户余额已用尽") : .ok,
            planLabel: "USD",
            metrics: metrics
        )
    }

    public static func parseKeyInfo(data: Data, accountId: UUID, now: Date = Date()) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dataObj = json["data"] as? [String: Any] else {
            return QuotaSnapshot(accountId: accountId, fetchedAt: now, status: .error("OpenRouter 返回数据格式异常"))
        }

        let limit = ProviderNetworkHelper.parseFlexibleDouble(dataObj["limit"])
        let limitRemaining = ProviderNetworkHelper.parseFlexibleDouble(dataObj["limit_remaining"])
        let usage = ProviderNetworkHelper.parseFlexibleDouble(dataObj["usage"]) ?? 0
        let usageDaily = ProviderNetworkHelper.parseFlexibleDouble(dataObj["usage_daily"]) ?? 0
        let usageMonthly = ProviderNetworkHelper.parseFlexibleDouble(dataObj["usage_monthly"]) ?? 0
        let label = dataObj["label"] as? String

        var metrics: [QuotaMetric] = []
        if let remaining = limitRemaining {
            let subtitle = limit.map { "Key 限额 \(QuotaFormatter.formatCurrency($0, currency: "USD")) · 已用 \(QuotaFormatter.formatCurrency(usage, currency: "USD"))" }
                ?? "累计已用 \(QuotaFormatter.formatCurrency(usage, currency: "USD"))"
            metrics.append(QuotaMetric(
                id: "key_remaining",
                title: "Key 剩余限额",
                isPrimary: true,
                kind: .currency(remaining: remaining, used: usage, total: limit, currency: "USD", subtitle: subtitle)
            ))
        } else {
            let subtitle = "今日 \(QuotaFormatter.formatCurrency(usageDaily, currency: "USD")) · 本月 \(QuotaFormatter.formatCurrency(usageMonthly, currency: "USD"))"
            metrics.append(QuotaMetric(
                id: "key_usage",
                title: "Key 累计消费（无上限）",
                isPrimary: true,
                kind: .currency(remaining: nil, used: usage, total: nil, currency: "USD", subtitle: subtitle)
            ))
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: .warning("当前为普通 Key，仅显示单 Key 用量（换用 Management Key 可查账户总余额）"),
            planLabel: label ?? "Key",
            metrics: metrics
        )
    }
}
