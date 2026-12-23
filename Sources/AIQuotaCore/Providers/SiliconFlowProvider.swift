import Foundation

public struct SiliconFlowProvider: QuotaProviderClient {
    public let providerType: ProviderType = .siliconFlow

    public init() {}

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard let apiKey = secret?.apiKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            return QuotaSnapshot(accountId: account.id, status: .needsAuth("请先填写硅基流动 API Key"))
        }

        var request = URLRequest(url: URL(string: "https://api.siliconflow.cn/v1/user/info")!)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return QuotaSnapshot(accountId: account.id, status: .error("无效的 HTTP 响应"))
            }
            if http.statusCode == 401 {
                return QuotaSnapshot(accountId: account.id, status: .needsAuth("硅基流动 API Key 无效 (HTTP 401)"))
            }
            guard (200...299).contains(http.statusCode) else {
                return QuotaSnapshot(
                    accountId: account.id,
                    status: .error(ProviderNetworkHelper.httpErrorMessage(statusCode: http.statusCode, data: data))
                )
            }
            return Self.parseUserInfo(data: data, accountId: account.id)
        } catch {
            return QuotaSnapshot(accountId: account.id, status: .error("网络请求失败：\(error.localizedDescription)"))
        }
    }

    public static func parseUserInfo(data: Data, accountId: UUID, now: Date = Date()) -> QuotaSnapshot {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dataObj = json["data"] as? [String: Any] else {
            return QuotaSnapshot(accountId: accountId, fetchedAt: now, status: .error("硅基流动返回数据格式异常"))
        }

        let total = ProviderNetworkHelper.parseFlexibleDouble(dataObj["totalBalance"])
            ?? ProviderNetworkHelper.parseFlexibleDouble(dataObj["balance"])
            ?? 0
        let charge = ProviderNetworkHelper.parseFlexibleDouble(dataObj["chargeBalance"]) ?? 0
        let gift = ProviderNetworkHelper.parseFlexibleDouble(dataObj["balance"]) ?? 0
        let email = (dataObj["email"] as? String) ?? (dataObj["name"] as? String)

        let subtitle = "充值 \(QuotaFormatter.formatCurrency(charge, currency: "CNY")) + 赠送 \(QuotaFormatter.formatCurrency(gift, currency: "CNY"))"

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: total <= 0 ? .warning("余额已用尽") : .ok,
            planLabel: "CNY",
            accountEmail: email,
            metrics: [
                QuotaMetric(
                    id: "total_balance",
                    title: "总可用余额",
                    isPrimary: true,
                    kind: .currency(remaining: total, used: nil, total: nil, currency: "CNY", subtitle: subtitle)
                )
            ]
        )
    }
}
