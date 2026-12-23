import Foundation

public enum TokenSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case codex
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "Google Antigravity"
        }
    }

    public var shortName: String {
        switch self {
        case .codex: return "Codex"
        case .antigravity: return "AGY"
        }
    }

    public var symbolName: String {
        switch self {
        case .codex: return "bubble.left.and.text.bubble.right.fill"
        case .antigravity: return "atom"
        }
    }
}

public struct TokenUsageEvent: Codable, Equatable, Sendable {
    public var id: String
    public var source: TokenSource
    public var timestamp: Date
    public var model: String
    public var effort: String?
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var outputTokens: Int
    public var reasoningTokens: Int

    public init(
        id: String,
        source: TokenSource,
        timestamp: Date,
        model: String,
        effort: String? = nil,
        inputTokens: Int,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        outputTokens: Int,
        reasoningTokens: Int = 0
    ) {
        self.id = id
        self.source = source
        self.timestamp = timestamp
        self.model = model
        self.effort = effort
        self.inputTokens = max(0, inputTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
        self.cacheWriteTokens = max(0, cacheWriteTokens)
        self.outputTokens = max(0, outputTokens)
        self.reasoningTokens = max(0, reasoningTokens)
    }

    public var totalTokens: Int {
        inputTokens + cacheReadTokens + cacheWriteTokens + outputTokens
    }

    public var isZero: Bool {
        totalTokens == 0
    }
}

public enum TokenTimeRangePreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case today
    case last7Days
    case thisMonth
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: return "今日"
        case .last7Days: return "7 天"
        case .thisMonth: return "本月"
        case .custom: return "自定义"
        }
    }
}

public struct TokenUsageFilter: Equatable, Sendable {
    public var preset: TokenTimeRangePreset
    public var customStartDate: Date
    public var customEndDate: Date
    public var sources: Set<TokenSource>
    public var selectedModels: Set<String>
    public var customModelQuery: String

    public init(
        preset: TokenTimeRangePreset = .today,
        customStartDate: Date? = nil,
        customEndDate: Date? = nil,
        sources: Set<TokenSource> = [],
        selectedModels: Set<String> = [],
        customModelQuery: String = "",
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let todayStart = calendar.startOfDay(for: now)
        let sevenDaysAgo = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart
        self.preset = preset
        self.customStartDate = customStartDate ?? sevenDaysAgo
        self.customEndDate = customEndDate ?? todayStart
        self.sources = sources
        self.selectedModels = selectedModels
        self.customModelQuery = customModelQuery
    }

    public func effectiveDateRange(now: Date = Date(), calendar: Calendar = .current) -> (start: Date, endExclusive: Date) {
        let todayStart = calendar.startOfDay(for: now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86400)

        switch preset {
        case .today:
            return (todayStart, tomorrowStart)
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart.addingTimeInterval(-6 * 86400)
            return (start, tomorrowStart)
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let start = calendar.date(from: comps) ?? todayStart
            return (start, tomorrowStart)
        case .custom:
            let d1 = calendar.startOfDay(for: customStartDate)
            let d2 = calendar.startOfDay(for: customEndDate)
            let start = min(d1, d2)
            let endDay = max(d1, d2)
            let endExclusive = calendar.date(byAdding: .day, value: 1, to: endDay) ?? endDay.addingTimeInterval(86400)
            return (start, endExclusive)
        }
    }

    public var parsedModelKeywords: [String] {
        let separators = CharacterSet(charactersIn: ",，\n\t ")
        return customModelQuery
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    public var hasModelFilter: Bool {
        !selectedModels.isEmpty || !parsedModelKeywords.isEmpty
    }

    public func matchesModel(_ model: String) -> Bool {
        let keywords = parsedModelKeywords
        if selectedModels.isEmpty && keywords.isEmpty {
            return true
        }
        if !selectedModels.isEmpty && selectedModels.contains(model) {
            return true
        }
        if !keywords.isEmpty {
            let lower = model.lowercased()
            if keywords.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return false
    }

    public func matchesSource(_ source: TokenSource) -> Bool {
        sources.isEmpty || sources.contains(source)
    }
}

public struct TokenTotals: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var outputTokens: Int
    public var reasoningTokens: Int
    public var requestCount: Int

    public init(
        inputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningTokens: Int = 0,
        requestCount: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.requestCount = requestCount
    }

    public static let zero = TokenTotals()

    public var totalPromptTokens: Int {
        inputTokens + cacheReadTokens + cacheWriteTokens
    }

    public var totalTokens: Int {
        totalPromptTokens + outputTokens
    }

    public var cacheHitRate: Double {
        let prompt = totalPromptTokens
        guard prompt > 0 else { return 0 }
        return Double(cacheReadTokens) / Double(prompt)
    }

    public mutating func add(_ event: TokenUsageEvent) {
        inputTokens += event.inputTokens
        cacheReadTokens += event.cacheReadTokens
        cacheWriteTokens += event.cacheWriteTokens
        outputTokens += event.outputTokens
        reasoningTokens += event.reasoningTokens
        requestCount += 1
    }
}

public struct ModelTokenBreakdown: Identifiable, Equatable, Sendable {
    public var id: String { "\(source.rawValue):\(model)" }
    public var source: TokenSource
    public var model: String
    public var totals: TokenTotals

    public init(source: TokenSource, model: String, totals: TokenTotals) {
        self.source = source
        self.model = model
        self.totals = totals
    }
}

public struct DailyTokenBucket: Identifiable, Equatable, Sendable {
    public var id: String
    public var date: Date
    public var totals: TokenTotals

    public init(id: String, date: Date, totals: TokenTotals) {
        self.id = id
        self.date = date
        self.totals = totals
    }
}

public struct TokenUsageReport: Equatable, Sendable {
    public var totals: TokenTotals
    public var byModel: [ModelTokenBreakdown]
    public var bySource: [TokenSource: TokenTotals]
    public var daily: [DailyTokenBucket]
    public var availableModels: [String]
    public var availableModelsBySource: [TokenSource: [String]]

    public init(
        totals: TokenTotals = .zero,
        byModel: [ModelTokenBreakdown] = [],
        bySource: [TokenSource: TokenTotals] = [:],
        daily: [DailyTokenBucket] = [],
        availableModels: [String] = [],
        availableModelsBySource: [TokenSource: [String]] = [:]
    ) {
        self.totals = totals
        self.byModel = byModel
        self.bySource = bySource
        self.daily = daily
        self.availableModels = availableModels
        self.availableModelsBySource = availableModelsBySource
    }
}

public struct ProviderQuickTokenSummary: Equatable, Sendable {
    public var todayTokens: Int
    public var last7DaysTokens: Int
    public var thisMonthTokens: Int

    public init(todayTokens: Int = 0, last7DaysTokens: Int = 0, thisMonthTokens: Int = 0) {
        self.todayTokens = todayTokens
        self.last7DaysTokens = last7DaysTokens
        self.thisMonthTokens = thisMonthTokens
    }

    public var hasAnyTokens: Bool {
        todayTokens > 0 || last7DaysTokens > 0 || thisMonthTokens > 0
    }
}

public struct TokenUsageScanResult: Sendable {
    public var events: [TokenUsageEvent]
    public var codexFileCount: Int
    public var antigravityFileCount: Int
    public var scannedAt: Date

    public init(
        events: [TokenUsageEvent],
        codexFileCount: Int,
        antigravityFileCount: Int,
        scannedAt: Date = Date()
    ) {
        self.events = events
        self.codexFileCount = codexFileCount
        self.antigravityFileCount = antigravityFileCount
        self.scannedAt = scannedAt
    }
}

public enum TokenFormatter {
    public static func formatCompact(_ count: Int) -> String {
        let absVal = abs(count)
        let sign = count < 0 ? "-" : ""
        if absVal >= 1_000_000_000 {
            return String(format: "%@%.2fB", sign, Double(absVal) / 1_000_000_000.0)
        } else if absVal >= 1_000_000 {
            let v = Double(absVal) / 1_000_000.0
            return v >= 100 ? String(format: "%@%.0fM", sign, v) : String(format: "%@%.2fM", sign, v)
        } else if absVal >= 1_000 {
            let v = Double(absVal) / 1_000.0
            return v >= 100 ? String(format: "%@%.0fK", sign, v) : String(format: "%@%.1fK", sign, v)
        }
        return "\(count)"
    }

    public static func formatExact(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.groupingSeparator = ","
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    public static func formatPercent(_ ratio: Double) -> String {
        let pct = max(0, min(100, ratio * 100.0))
        if pct > 0 && pct < 1 {
            return String(format: "%.1f%%", pct)
        }
        return "\(Int(pct.rounded()))%"
    }
}
