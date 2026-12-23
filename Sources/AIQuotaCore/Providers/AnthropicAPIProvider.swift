import Foundation

public struct AnthropicAPIProvider: QuotaProviderClient {
    public let providerType: ProviderType = .anthropicAPI

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard let apiKey = secret?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("请先填写 Anthropic Admin API Key"))
        }

        let now = Date()
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let startingAt = iso.string(from: ProviderNetworkHelper.startOfCurrentMonthUTC(now: now))
        let endingAt = iso.string(from: now)

        var components = URLComponents(string: "https://api.anthropic.com/v1/organizations/cost_report")!
        components.queryItems = [
            URLQueryItem(name: "starting_at", value: startingAt),
            URLQueryItem(name: "ending_at", value: endingAt),
            URLQueryItem(name: "bucket_width", value: "1d")
        ]

        var request = URLRequest(url: components.url!)
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .needsAuth("需要 Anthropic Admin API Key (HTTP \(http.statusCode))")
                )
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: data))
                )
            }
            return Self.parseCostReport(
                data: data,
                accountId: account.id,
                monthlyBudgetUSD: account.monthlyBudgetUSD,
                now: now
            )
        } catch {
            return QuotaSnapshot(accountId: account.id, status: .error("网络请求失败：\(error.localizedDescription)"))
        }
    }

    public static func parseCostReport(
        data: Data,
        accountId: UUID,
        monthlyBudgetUSD: Double?,
        now: Date = Date()
    ) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let buckets = json["data"] as? [[String: Any]] else {
            return QuotaSnapshot(accountId: accountId, fetchedAt: now, status: .error("Anthropic Cost Report 返回格式异常"))
        }

        let todayStart = ProviderNetworkHelper.startOfTodayUTC(now: now)
        var monthCents = 0.0
        var todayCents = 0.0

        for bucket in buckets {
            let bucketStart = ProviderNetworkHelper.parseISO8601Date(bucket["starting_at"] as? String)
            let results = (bucket["results"] as? [[String: Any]]) ?? []
            for item in results {
                let cents = ProviderNetworkHelper.parseFlexibleDouble(item["amount"]) ?? 0
                monthCents += cents
                if let bucketStart = bucketStart, bucketStart >= todayStart {
                    todayCents += cents
                }
            }
        }

        // Anthropic returns lowest currency unit (cents) as decimal string -> divide by 100 for USD
        let monthUSD = monthCents / 100.0
        let todayUSD = todayCents / 100.0

        var metrics: [QuotaMetric] = []
        var status: SnapshotStatus = .ok

        if let budget = monthlyBudgetUSD, budget > 0 {
            let remaining = max(0, budget - monthUSD)
            let remainingPct = max(0, min(100, (remaining / budget) * 100.0))
            let subtitle = "本月已用 \(QuotaFormatter.formatCurrency(monthUSD)) / 预算 \(QuotaFormatter.formatCurrency(budget)) · 今日 \(QuotaFormatter.formatCurrency(todayUSD))"
            metrics.append(QuotaMetric(
                id: "budget_remaining",
                title: "本月剩余预算",
                isPrimary: true,
                kind: .currency(remaining: remaining, used: monthUSD, total: budget, currency: "USD", subtitle: subtitle)
            ))
            metrics.append(QuotaMetric(
                id: "budget_pct",
                title: "预算剩余比例",
                isPrimary: false,
                kind: .percentage(remaining: remainingPct, used: 100 - remainingPct, resetAt: nil, windowLabel: "月度预算")
            ))
            if monthUSD >= budget {
                status = .warning("本月消费已达到设定预算")
            }
        } else {
            metrics.append(QuotaMetric(
                id: "month_spend",
                title: "本月累计消费",
                isPrimary: true,
                kind: .currency(
                    remaining: nil,
                    used: monthUSD,
                    total: nil,
                    currency: "USD",
                    subtitle: "今日 \(QuotaFormatter.formatCurrency(todayUSD))（可在设置中填入月度预算）"
                )
            ))
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: status,
            planLabel: "Admin USD",
            metrics: metrics
        )
    }
}
