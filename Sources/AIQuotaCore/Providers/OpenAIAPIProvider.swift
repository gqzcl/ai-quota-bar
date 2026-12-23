import Foundation

public struct OpenAIAPIProvider: QuotaProviderClient {
    public let providerType: ProviderType = .openAIAPI

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard let apiKey = secret?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("请先填写 OpenAI Admin API Key"))
        }

        let now = Date()
        let monthStart = Int(ProviderNetworkHelper.startOfCurrentMonthUTC(now: now).timeIntervalSince1970)
        let todayStart = Int(ProviderNetworkHelper.startOfTodayUTC(now: now).timeIntervalSince1970)

        var monthTotal = 0.0
        var todayTotal = 0.0
        var nextPage: String? = nil
        var pagesFetched = 0

        do {
            repeat {
                var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
                var queryItems = [
                    URLQueryItem(name: "start_time", value: String(monthStart)),
                    URLQueryItem(name: "bucket_width", value: "1d"),
                    URLQueryItem(name: "limit", value: "31")
                ]
                if let page = nextPage {
                    queryItems.append(URLQueryItem(name: "page", value: page))
                }
                components.queryItems = queryItems

                var request = URLRequest(url: components.url!)
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"))
                }
                if http.statusCode == 401 || http.statusCode == 403 {
                    return QuotaSnapshot(
                        accountId: account.id,
                        status: .needsAuth("需要具备组织管理权限的 OpenAI Admin Key (HTTP \(http.statusCode))")
                    )
                }
                guard (200...299).contains(http.statusCode) else {
                    return QuotaSnapshot(
                        accountId: account.id,
                        status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: data))
                    )
                }

                guard let pageResult = Self.parseCostsPage(data: data, todayStartTimestamp: todayStart) else {
                    return QuotaSnapshot(accountId: account.id, status: .error("OpenAI Costs 返回格式异常"))
                }
                monthTotal += pageResult.monthSum
                todayTotal += pageResult.todaySum
                nextPage = pageResult.hasMore ? pageResult.nextPage : nil
                pagesFetched += 1
            } while nextPage != nil && pagesFetched < 10

            return Self.buildSnapshot(
                accountId: account.id,
                monthUsed: monthTotal,
                todayUsed: todayTotal,
                monthlyBudgetUSD: account.monthlyBudgetUSD,
                now: now
            )
        } catch {
            return QuotaSnapshot(accountId: account.id, status: .error("网络请求失败：\(error.localizedDescription)"))
        }
    }

    public struct CostsPageResult: Equatable, Sendable {
        public let monthSum: Double
        public let todaySum: Double
        public let hasMore: Bool
        public let nextPage: String?
    }

    public static func parseCostsPage(data: Data, todayStartTimestamp: Int) -> CostsPageResult? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let buckets = json["data"] as? [[String: Any]] else {
            return nil
        }

        var monthSum = 0.0
        var todaySum = 0.0

        for bucket in buckets {
            let startTime = ProviderNetworkHelper.parseFlexibleDouble(bucket["start_time"]).map { Int($0) } ?? 0
            let results = (bucket["results"] as? [[String: Any]]) ?? []
            for item in results {
                let amountObj = item["amount"] as? [String: Any]
                let value = ProviderNetworkHelper.parseFlexibleDouble(amountObj?["value"]) ?? 0
                monthSum += value
                if startTime >= todayStartTimestamp {
                    todaySum += value
                }
            }
        }

        let hasMore = (json["has_more"] as? Bool) ?? false
        let nextPage = json["next_page"] as? String
        return CostsPageResult(monthSum: monthSum, todaySum: todaySum, hasMore: hasMore, nextPage: nextPage)
    }

    public static func buildSnapshot(
        accountId: UUID,
        monthUsed: Double,
        todayUsed: Double,
        monthlyBudgetUSD: Double?,
        now: Date = Date()
    ) -> QuotaSnapshot {
        var metrics: [QuotaMetric] = []
        var status: SnapshotStatus = .ok

        if let budget = monthlyBudgetUSD, budget > 0 {
            let remaining = max(0, budget - monthUsed)
            let remainingPct = max(0, min(100, (remaining / budget) * 100.0))
            let subtitle = "本月已用 \(QuotaFormatter.formatCurrency(monthUsed)) / 预算 \(QuotaFormatter.formatCurrency(budget)) · 今日 \(QuotaFormatter.formatCurrency(todayUsed))"
            metrics.append(QuotaMetric(
                id: "budget_remaining",
                title: "本月剩余预算",
                isPrimary: true,
                kind: .currency(remaining: remaining, used: monthUsed, total: budget, currency: "USD", subtitle: subtitle)
            ))
            metrics.append(QuotaMetric(
                id: "budget_pct",
                title: "预算剩余比例",
                isPrimary: false,
                kind: .percentage(remaining: remainingPct, used: 100 - remainingPct, resetAt: nil, windowLabel: "月度预算")
            ))
            if monthUsed >= budget {
                status = .warning("本月消费已达到设定预算")
            }
        } else {
            metrics.append(QuotaMetric(
                id: "month_spend",
                title: "本月累计消费",
                isPrimary: true,
                kind: .currency(
                    remaining: nil,
                    used: monthUsed,
                    total: nil,
                    currency: "USD",
                    subtitle: "今日 \(QuotaFormatter.formatCurrency(todayUsed))（可在设置中填入月度预算）"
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
