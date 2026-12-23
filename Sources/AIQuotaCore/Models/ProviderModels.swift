import Foundation

public enum ProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case chatgptCodex
    case gemini
    case antigravity
    case openRouter
    case deepSeek
    case openAIAPI
    case anthropicAPI
    case siliconFlow

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chatgptCodex: return "ChatGPT / Codex"
        case .gemini: return "Gemini / Google AI"
        case .antigravity: return "Google Antigravity (AGY)"
        case .openRouter: return "OpenRouter API"
        case .deepSeek: return "DeepSeek API"
        case .openAIAPI: return "OpenAI API"
        case .anthropicAPI: return "Anthropic API"
        case .siliconFlow: return "硅基流动 SiliconFlow"
        }
    }

    public var shortName: String {
        switch self {
        case .chatgptCodex: return "ChatGPT"
        case .gemini: return "Gemini"
        case .antigravity: return "Antigravity"
        case .openRouter: return "OpenRouter"
        case .deepSeek: return "DeepSeek"
        case .openAIAPI: return "OpenAI API"
        case .anthropicAPI: return "Anthropic"
        case .siliconFlow: return "硅基流动"
        }
    }

    public var symbolName: String {
        switch self {
        case .chatgptCodex: return "bubble.left.and.text.bubble.right.fill"
        case .gemini: return "sparkles"
        case .antigravity: return "atom"
        case .openRouter: return "point.3.connected.trianglepath.dotted"
        case .deepSeek: return "waveform.path.ecg"
        case .openAIAPI: return "key.fill"
        case .anthropicAPI: return "cpu.fill"
        case .siliconFlow: return "cloud.fill"
        }
    }

    public var supportedAuthModes: [AuthMode] {
        switch self {
        case .chatgptCodex:
            return [.localCLI, .chromeExtension, .webLogin]
        case .gemini:
            return [.chromeExtension, .webLogin, .localCLI]
        case .antigravity:
            return [.localCLI]
        case .openRouter, .deepSeek, .openAIAPI, .anthropicAPI, .siliconFlow:
            return [.apiKey]
        }
    }

    public var defaultAuthMode: AuthMode {
        supportedAuthModes[0]
    }

    public var supportsMonthlyBudget: Bool {
        self == .openAIAPI || self == .anthropicAPI
    }

    public var defaultCredentialPath: String? {
        switch self {
        case .chatgptCodex:
            return NSString(string: "~/.codex/auth.json").expandingTildeInPath
        case .gemini:
            return NSString(string: "~/.gemini/oauth_creds.json").expandingTildeInPath
        case .antigravity:
            return NSString(string: "~/.local/bin/agy").expandingTildeInPath
        default:
            return nil
        }
    }

    public var apiKeyHint: String {
        switch self {
        case .openRouter:
            return "推荐使用 Management Key（查总余额），普通 API Key 会自动回退查单 Key 限额。"
        case .deepSeek:
            return "填入 DeepSeek API Key，将调用 /user/balance 查询 CNY/USD 余额。"
        case .openAIAPI:
            return "需要 OpenAI Admin API Key，将查询本月 /v1/organization/costs 消费。可填入月度预算自动算剩余。"
        case .anthropicAPI:
            return "需要 Anthropic Admin API Key，将查询本月 cost_report 消费（自动换算美分→美元）。"
        case .siliconFlow:
            return "填入硅基流动 API Key，将调用 /v1/user/info 查询人民币余额。"
        default:
            return ""
        }
    }

    public var isSubscription: Bool {
        self == .chatgptCodex || self == .gemini || self == .antigravity
    }
}

public enum AuthMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case localCLI
    case chromeExtension
    case webLogin
    case apiKey

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .localCLI: return "自动读取本地 CLI 凭证"
        case .chromeExtension: return "Chrome 浏览器同步"
        case .webLogin: return "内置网页登录"
        case .apiKey: return "API Key"
        }
    }
}

public struct AccountConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var provider: ProviderType
    public var authMode: AuthMode
    public var isEnabled: Bool
    public var pinnedInMenuBar: Bool
    public var customCredentialPath: String?
    public var monthlyBudgetUSD: Double?
    public var notes: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        provider: ProviderType,
        authMode: AuthMode,
        isEnabled: Bool = true,
        pinnedInMenuBar: Bool = false,
        customCredentialPath: String? = nil,
        monthlyBudgetUSD: Double? = nil,
        notes: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.authMode = authMode
        self.isEnabled = isEnabled
        self.pinnedInMenuBar = pinnedInMenuBar
        self.customCredentialPath = customCredentialPath
        self.monthlyBudgetUSD = monthlyBudgetUSD
        self.notes = notes
        self.createdAt = createdAt
    }

    public var effectiveCredentialPath: String? {
        if let custom = customCredentialPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return NSString(string: custom).expandingTildeInPath
        }
        return provider.defaultCredentialPath
    }
}

public enum MetricKind: Codable, Equatable, Sendable {
    case percentage(remaining: Double, used: Double, resetAt: Date?, windowLabel: String?)
    case currency(remaining: Double?, used: Double?, total: Double?, currency: String, subtitle: String?)
    case status(label: String, detail: String?)
}

public struct QuotaMetric: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var isPrimary: Bool
    public var kind: MetricKind

    public init(id: String, title: String, isPrimary: Bool = false, kind: MetricKind) {
        self.id = id
        self.title = title
        self.isPrimary = isPrimary
        self.kind = kind
    }
}

public enum SnapshotStatus: Codable, Equatable, Sendable {
    case ok
    case warning(String)
    case needsAuth(String)
    case error(String)

    public var isHealthy: Bool {
        switch self {
        case .ok, .warning: return true
        case .needsAuth, .error: return false
        }
    }

    public var message: String? {
        switch self {
        case .ok: return nil
        case .warning(let msg), .needsAuth(let msg), .error(let msg): return msg
        }
    }
}

public struct QuotaSnapshot: Codable, Equatable, Sendable {
    public var accountId: UUID
    public var fetchedAt: Date
    public var status: SnapshotStatus
    public var planLabel: String?
    public var accountEmail: String?
    public var metrics: [QuotaMetric]

    public init(
        accountId: UUID,
        fetchedAt: Date = Date(),
        status: SnapshotStatus,
        planLabel: String? = nil,
        accountEmail: String? = nil,
        metrics: [QuotaMetric] = []
    ) {
        self.accountId = accountId
        self.fetchedAt = fetchedAt
        self.status = status
        self.planLabel = planLabel
        self.accountEmail = accountEmail
        self.metrics = metrics
    }

    public var primaryMetric: QuotaMetric? {
        metrics.first(where: { $0.isPrimary }) ?? metrics.first
    }

    public var hasDataMetrics: Bool {
        metrics.contains { metric in
            switch metric.kind {
            case .percentage, .currency:
                return true
            case .status:
                return status == .ok
            }
        }
    }

    /// Keeps previously fetched metrics when a refresh fails or returns only a placeholder status.
    public func preservingPreviousMetrics(from previous: QuotaSnapshot?) -> QuotaSnapshot {
        guard let previous = previous, !previous.metrics.isEmpty else {
            return self
        }

        let shouldPreserve = (!status.isHealthy && metrics.isEmpty)
            || (!hasDataMetrics && previous.hasDataMetrics)

        guard shouldPreserve else {
            return self
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: previous.fetchedAt,
            status: status,
            planLabel: planLabel ?? previous.planLabel,
            accountEmail: accountEmail ?? previous.accountEmail,
            metrics: previous.metrics
        )
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var refreshIntervalMinutes: Int
    public var showMenuBarText: Bool
    public var launchAtLoginHintDismissed: Bool

    public init(
        refreshIntervalMinutes: Int = 5,
        showMenuBarText: Bool = true,
        launchAtLoginHintDismissed: Bool = false
    ) {
        self.refreshIntervalMinutes = refreshIntervalMinutes
        self.showMenuBarText = showMenuBarText
        self.launchAtLoginHintDismissed = launchAtLoginHintDismissed
    }
}

public struct AccountSecret: Codable, Equatable, Sendable {
    public var apiKey: String?
    public var webAccessToken: String?
    public var webAccountId: String?
    public var webEmail: String?
    public var updatedAt: Date?

    public init(
        apiKey: String? = nil,
        webAccessToken: String? = nil,
        webAccountId: String? = nil,
        webEmail: String? = nil,
        updatedAt: Date? = Date()
    ) {
        self.apiKey = apiKey
        self.webAccessToken = webAccessToken
        self.webAccountId = webAccountId
        self.webEmail = webEmail
        self.updatedAt = updatedAt
    }
}

public enum QuotaFormatter {
    public static func currencySymbol(for code: String) -> String {
        switch code.uppercased() {
        case "USD": return "$"
        case "CNY", "RMB": return "¥"
        case "EUR": return "€"
        case "GBP": return "£"
        case "JPY": return "¥"
        default: return code.uppercased() + " "
        }
    }

    public static func formatCurrency(_ value: Double, currency: String = "USD") -> String {
        let symbol = currencySymbol(for: currency)
        let absVal = abs(value)
        let formatted: String
        if absVal >= 100 {
            formatted = String(format: "%.2f", absVal)
        } else if absVal >= 1 {
            formatted = String(format: "%.2f", absVal)
        } else if absVal > 0 && absVal < 0.01 {
            formatted = String(format: "%.4f", absVal)
        } else {
            formatted = String(format: "%.2f", absVal)
        }
        return value < 0 ? "-\(symbol)\(formatted)" : "\(symbol)\(formatted)"
    }

    public static func formatPercentage(_ value: Double) -> String {
        let clamped = max(0, min(100, value))
        if abs(clamped.rounded() - clamped) < 0.05 {
            return "\(Int(clamped.rounded()))%"
        }
        return String(format: "%.1f%%", clamped)
    }

    public static func formatResetCountdown(to resetAt: Date, now: Date = Date()) -> String {
        let interval = resetAt.timeIntervalSince(now)
        if interval <= 0 {
            return "即将重置"
        }
        let totalMinutes = Int(ceil(interval / 60))
        let days = totalMinutes / (60 * 24)
        let hours = (totalMinutes % (60 * 24)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.dateFormat = "M月d日 HH:mm"
            if days >= 2 {
                return "\(days)天\(hours)小时后重置 · \(formatter.string(from: resetAt))"
            }
            return "\(days)天\(hours)小时后重置"
        } else if hours > 0 {
            return minutes > 0 ? "\(hours)小时\(minutes)分后重置" : "\(hours)小时后重置"
        } else {
            return "\(max(1, minutes))分钟后重置"
        }
    }

    public static func formatRelativeTime(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 15 { return "刚刚" }
        if seconds < 60 { return "\(seconds) 秒前" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) 分钟前" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours) 小时前" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    public static func formatWindowLabel(seconds: Int?) -> String {
        guard let seconds = seconds else { return "当前窗口" }
        switch seconds {
        case 17000...19000: return "5 小时额度"
        case 85000...88000: return "24 小时额度"
        case 600000...610000: return "每周额度"
        case 2500000...2700000: return "每月额度"
        default:
            if seconds >= 86400 {
                let days = Int(round(Double(seconds) / 86400.0))
                return "\(days) 天额度"
            } else if seconds >= 3600 {
                let hours = Int(round(Double(seconds) / 3600.0))
                return "\(hours) 小时额度"
            }
            return "当前窗口"
        }
    }
}
