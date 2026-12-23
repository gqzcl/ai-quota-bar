import Foundation

public protocol QuotaProviderClient: Sendable {
    var providerType: ProviderType { get }
    func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot
}

public enum ProviderNetworkHelper {
    public static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.2 Safari/605.1.15",
            "Accept": "application/json"
        ]
        return URLSession(configuration: config)
    }

    public static func httpErrorMessage(statusCode: Int, data: Data) -> String {
        if let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let errorObj = json["error"] as? [String: Any], let msg = errorObj["message"] as? String {
                return "HTTP \(statusCode): \(msg)"
            }
            if let msg = json["message"] as? String {
                return "HTTP \(statusCode): \(msg)"
            }
            if let detail = json["detail"] as? String {
                return "HTTP \(statusCode): \(detail)"
            }
        }
        return "请求失败 (HTTP \(statusCode))"
    }

    public static func parseFlexibleDouble(_ value: Any?) -> Double? {
        if let d = value as? Double { return d }
        if let i = value as? Int { return Double(i) }
        if let s = value as? String {
            return Double(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }

    public static func parseISO8601Date(_ string: String?) -> Date? {
        guard let string = string, !string.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: string) { return d }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    public static func startOfCurrentMonthUTC(now: Date = Date()) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = calendar.dateComponents([.year, .month], from: now)
        return calendar.date(from: components) ?? now
    }

    public static func startOfTodayUTC(now: Date = Date()) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.startOfDay(for: now)
    }
}
