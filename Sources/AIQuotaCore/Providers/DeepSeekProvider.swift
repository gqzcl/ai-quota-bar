import Foundation

public struct DeepSeekProvider: QuotaProviderClient {
    public let providerType: ProviderType = .deepSeek

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard let apiKey = secret?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("请先填写 DeepSeek API Key"))
        }

        var request = URLRequest(url: URL(string: "https://api.deepseek.com/user/balance")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"))
            }
            if http.statusCode == 401 {
                return QuotaSnapshot(accountId: account.id, status: .needsAuth("DeepSeek API Key 无效 (HTTP 401)"))
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: data))
                )
            }
            return Self.parseBalance(data: data, accountId: account.id)
        } catch {
            return QuotaSnapshot(accountId: account.id, status: .error("网络请求失败：\(error.localizedDescription)"))
        }
    }

    public static func parseBalance(data: Data, accountId: UUID, now: Date = Date()) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return QuotaSnapshot(accountId: accountId, fetchedAt: now, status: .error("DeepSeek 返回数据格式异常"))
        }

        let isAvailable = (json["is_available"] as? Bool) ?? true
        let infos = (json["balance_infos"] as? [[String: Any]]) ?? []

        var metrics: [QuotaMetric] = []
        var firstCurrency: String?

        for (index, info) in infos.enumerated() {
            let currency = (info["currency"] as? String) ?? "CNY"
            if firstCurrency == nil { firstCurrency = currency }
            let total = ProviderNetworkHelper.parseFlexibleDouble(info["total_balance"]) ?? 0
            let granted = ProviderNetworkHelper.parseFlexibleDouble(info["granted_balance"]) ?? 0
            let toppedUp = ProviderNetworkHelper.parseFlexibleDouble(info["topped_up_balance"]) ?? 0

            let subtitle = "充值 \(QuotaFormatter.formatCurrency(toppedUp, currency: currency)) + 赠送 \(QuotaFormatter.formatCurrency(granted, currency: currency))"
            metrics.append(QuotaMetric(
                id: "balance_\(currency)",
                title: "可用余额 (\(currency))",
                isPrimary: index == 0,
                kind: .currency(remaining: total, used: nil, total: nil, currency: currency, subtitle: subtitle)
            ))
        }

        if metrics.isEmpty {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .warning("未返回余额详情"),
                planLabel: firstCurrency,
                metrics: [QuotaMetric(id: "empty", title: "余额", isPrimary: true, kind: .status(label: isAvailable ? "可用" : "不可用", detail: nil))]
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: isAvailable ? .ok : .warning("账户当前余额不足，API 调用已暂停"),
            planLabel: firstCurrency,
            metrics: metrics
        )
    }
}
