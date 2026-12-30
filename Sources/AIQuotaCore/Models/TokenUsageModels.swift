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

public enum TokenHostIdentity {
    public static let localId = "local"
    public static let localDisplayName = "本机"
}

public struct RemoteHostConfig: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var sshTarget: String
    public var port: Int
    public var isEnabled: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        sshTarget: String,
        port: Int = 22,
        isEnabled: Bool = true,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.sshTarget = sshTarget
        self.port = (1...65535).contains(port) ? port : 22
        self.isEnabled = isEnabled
        self.createdAt = createdAt
    }

    public var hostKey: String { "remote:\(id.uuidString)" }
}

public struct RemoteHostSyncStatus: Equatable, Sendable {
    public var hostId: UUID
    public var isOnline: Bool
    public var lastSyncedAt: Date?
    public var codexFileCount: Int
    public var antigravityFileCount: Int
    public var eventCount: Int
    public var errorMessage: String?

    public init(
        hostId: UUID,
        isOnline: Bool,
        lastSyncedAt: Date? = nil,
        codexFileCount: Int = 0,
        antigravityFileCount: Int = 0,
        eventCount: Int = 0,
        errorMessage: String? = nil
    ) {
        self.hostId = hostId
        self.isOnline = isOnline
        self.lastSyncedAt = lastSyncedAt
        self.codexFileCount = codexFileCount
        self.antigravityFileCount = antigravityFileCount
        self.eventCount = eventCount
        self.errorMessage = errorMessage
    }
}

public struct TokenHostOption: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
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
    public var durationMs: Int?
    public var ttftMs: Int?
    public var hostId: String?
    public var hostName: String?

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
        reasoningTokens: Int = 0,
        durationMs: Int? = nil,
        ttftMs: Int? = nil,
        hostId: String? = nil,
        hostName: String? = nil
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
        self.durationMs = durationMs.flatMap { $0 > 0 ? $0 : nil }
        self.ttftMs = ttftMs.flatMap { $0 >= 0 ? $0 : nil }
        self.hostId = hostId
        self.hostName = hostName
    }

    public var effectiveHostId: String {
        if let h = hostId?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty {
            return h
        }
        return TokenHostIdentity.localId
    }

    public var effectiveHostName: String {
        if let n = hostName?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            return n
        }
        return TokenHostIdentity.localDisplayName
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
    case recentHours
    case last7Days
    case thisMonth
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .today: return "今日"
        case .recentHours: return "近小时"
        case .last7Days: return "7 天"
        case .thisMonth: return "本月"
        case .custom: return "自定义"
        }
    }
}

public enum TrendGranularity: String, Codable, Equatable, Sendable {
    case hourly
    case daily
}

public struct TokenUsageFilter: Equatable, Sendable {
    public var preset: TokenTimeRangePreset
    public var recentHours: Int
    public var customStartDate: Date
    public var customEndDate: Date
    public var sources: Set<TokenSource>
    public var selectedHosts: Set<String>
    public var selectedModels: Set<String>
    public var customModelQuery: String

    public init(
        preset: TokenTimeRangePreset = .today,
        recentHours: Int = 5,
        customStartDate: Date? = nil,
        customEndDate: Date? = nil,
        sources: Set<TokenSource> = [],
        selectedHosts: Set<String> = [],
        selectedModels: Set<String> = [],
        customModelQuery: String = "",
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        let todayStart = calendar.startOfDay(for: now)
        let currentHour = Self.truncateToHour(now, calendar: calendar)
        self.preset = preset
        self.recentHours = max(1, min(168, recentHours))
        self.customStartDate = customStartDate ?? todayStart
        self.customEndDate = customEndDate ?? currentHour
        self.sources = sources
        self.selectedHosts = selectedHosts
        self.selectedModels = selectedModels
        self.customModelQuery = customModelQuery
    }

    public static func truncateToHour(_ date: Date, calendar: Calendar = .current) -> Date {
        let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return calendar.date(from: comps) ?? date
    }

    public func effectiveDateRange(now: Date = Date(), calendar: Calendar = .current) -> (start: Date, endExclusive: Date) {
        let todayStart = calendar.startOfDay(for: now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86400)

        switch preset {
        case .today:
            return (todayStart, tomorrowStart)
        case .recentHours:
            let clampedHours = max(1, min(168, recentHours))
            let start = now.addingTimeInterval(-TimeInterval(clampedHours * 3600))
            return (start, now.addingTimeInterval(1))
        case .last7Days:
            let start = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart.addingTimeInterval(-6 * 86400)
            return (start, tomorrowStart)
        case .thisMonth:
            let comps = calendar.dateComponents([.year, .month], from: now)
            let start = calendar.date(from: comps) ?? todayStart
            return (start, tomorrowStart)
        case .custom:
            let h1 = Self.truncateToHour(customStartDate, calendar: calendar)
            let h2 = Self.truncateToHour(customEndDate, calendar: calendar)
            let start = min(h1, h2)
            let endHour = max(h1, h2)
            let endExclusive = calendar.date(byAdding: .hour, value: 1, to: endHour) ?? endHour.addingTimeInterval(3600)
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

    public func matchesHost(_ hostId: String) -> Bool {
        selectedHosts.isEmpty || selectedHosts.contains(hostId)
    }
}

public struct TokenTotals: Codable, Equatable, Sendable {
    public var inputTokens: Int
    public var cacheReadTokens: Int
    public var cacheWriteTokens: Int
    public var outputTokens: Int
    public var reasoningTokens: Int
    public var requestCount: Int
    public var timedOutputTokens: Int
    public var totalDurationMs: Int
    public var ttftCount: Int
    public var totalTTFTMs: Int
    public var estimatedCostUSD: Double
    public var cacheSavedCostUSD: Double
    public var pricedRequestCount: Int
    public var unpricedRequestCount: Int

    public init(
        inputTokens: Int = 0,
        cacheReadTokens: Int = 0,
        cacheWriteTokens: Int = 0,
        outputTokens: Int = 0,
        reasoningTokens: Int = 0,
        requestCount: Int = 0,
        timedOutputTokens: Int = 0,
        totalDurationMs: Int = 0,
        ttftCount: Int = 0,
        totalTTFTMs: Int = 0,
        estimatedCostUSD: Double = 0,
        cacheSavedCostUSD: Double = 0,
        pricedRequestCount: Int = 0,
        unpricedRequestCount: Int = 0
    ) {
        self.inputTokens = inputTokens
        self.cacheReadTokens = cacheReadTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.requestCount = requestCount
        self.timedOutputTokens = timedOutputTokens
        self.totalDurationMs = totalDurationMs
        self.ttftCount = ttftCount
        self.totalTTFTMs = totalTTFTMs
        self.estimatedCostUSD = estimatedCostUSD
        self.cacheSavedCostUSD = cacheSavedCostUSD
        self.pricedRequestCount = pricedRequestCount
        self.unpricedRequestCount = unpricedRequestCount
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

    public var outputTokensPerSecond: Double? {
        guard totalDurationMs > 0 && timedOutputTokens > 0 else { return nil }
        return Double(timedOutputTokens) / (Double(totalDurationMs) / 1000.0)
    }

    public var averageTTFTMs: Double? {
        guard ttftCount > 0 else { return nil }
        return Double(totalTTFTMs) / Double(ttftCount)
    }

    public func tokensPerHour(over elapsedSeconds: TimeInterval) -> Double {
        guard elapsedSeconds > 0 else { return 0 }
        return Double(totalTokens) / (elapsedSeconds / 3600.0)
    }

    public func tokensPerMinute(over elapsedSeconds: TimeInterval) -> Double {
        guard elapsedSeconds > 0 else { return 0 }
        return Double(totalTokens) / (elapsedSeconds / 60.0)
    }

    public mutating func add(_ event: TokenUsageEvent, costUSD: Double? = nil, savedUSD: Double? = nil) {
        inputTokens += event.inputTokens
        cacheReadTokens += event.cacheReadTokens
        cacheWriteTokens += event.cacheWriteTokens
        outputTokens += event.outputTokens
        reasoningTokens += event.reasoningTokens
        requestCount += 1
        if let dur = event.durationMs, dur > 0, event.outputTokens > 0 {
            timedOutputTokens += event.outputTokens
            totalDurationMs += dur
        }
        if let ttft = event.ttftMs, ttft >= 0 {
            totalTTFTMs += ttft
            ttftCount += 1
        }
        if let costUSD = costUSD {
            estimatedCostUSD += costUSD
            cacheSavedCostUSD += max(0, savedUSD ?? 0)
            pricedRequestCount += 1
        } else {
            unpricedRequestCount += 1
        }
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

public struct BucketModelSegment: Identifiable, Equatable, Sendable {
    public var id: String { "\(source.rawValue):\(model)" }
    public var source: TokenSource
    public var model: String
    public var tokens: Int

    public init(source: TokenSource, model: String, tokens: Int) {
        self.source = source
        self.model = model
        self.tokens = tokens
    }
}

public struct DailyTokenBucket: Identifiable, Equatable, Sendable {
    public var id: String
    public var date: Date
    public var totals: TokenTotals
    public var byModel: [BucketModelSegment]

    public init(id: String, date: Date, totals: TokenTotals, byModel: [BucketModelSegment] = []) {
        self.id = id
        self.date = date
        self.totals = totals
        self.byModel = byModel
    }
}

public struct TokenUsageReport: Equatable, Sendable {
    public var totals: TokenTotals
    public var byModel: [ModelTokenBreakdown]
    public var bySource: [TokenSource: TokenTotals]
    public var byHost: [String: TokenTotals]
    public var daily: [DailyTokenBucket]
    public var trendGranularity: TrendGranularity
    public var elapsedSeconds: TimeInterval
    public var availableModels: [String]
    public var availableModelsBySource: [TokenSource: [String]]
    public var availableHosts: [TokenHostOption]

    public var tokensPerHour: Double {
        totals.tokensPerHour(over: elapsedSeconds)
    }

    public var tokensPerMinute: Double {
        totals.tokensPerMinute(over: elapsedSeconds)
    }

    public init(
        totals: TokenTotals = .zero,
        byModel: [ModelTokenBreakdown] = [],
        bySource: [TokenSource: TokenTotals] = [:],
        byHost: [String: TokenTotals] = [:],
        daily: [DailyTokenBucket] = [],
        trendGranularity: TrendGranularity = .daily,
        elapsedSeconds: TimeInterval = 3600,
        availableModels: [String] = [],
        availableModelsBySource: [TokenSource: [String]] = [:],
        availableHosts: [TokenHostOption] = []
    ) {
        self.totals = totals
        self.byModel = byModel
        self.bySource = bySource
        self.byHost = byHost
        self.daily = daily
        self.trendGranularity = trendGranularity
        self.elapsedSeconds = max(60, elapsedSeconds)
        self.availableModels = availableModels
        self.availableModelsBySource = availableModelsBySource
        self.availableHosts = availableHosts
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

    public static func formatRate(_ countPerUnit: Double, unit: String) -> String {
        let clamped = max(0, countPerUnit)
        if clamped == 0 {
            return "0/\(unit)"
        }
        if clamped >= 1_000_000_000 {
            return String(format: "%.2fB/%@", clamped / 1_000_000_000.0, unit)
        } else if clamped >= 1_000_000 {
            let v = clamped / 1_000_000.0
            return v >= 100 ? String(format: "%.0fM/%@", v, unit) : String(format: "%.2fM/%@", v, unit)
        } else if clamped >= 1_000 {
            let v = clamped / 1_000.0
            return v >= 100 ? String(format: "%.0fK/%@", v, unit) : String(format: "%.1fK/%@", v, unit)
        } else if clamped >= 10 {
            return String(format: "%.0f/%@", clamped, unit)
        }
        return String(format: "%.1f/%@", clamped, unit)
    }

    public static func formatTokensPerSecond(_ tps: Double) -> String {
        let clamped = max(0, tps)
        if clamped >= 100 {
            return String(format: "%.0f tok/s", clamped)
        }
        return String(format: "%.1f tok/s", clamped)
    }

    public static func formatLatencyMs(_ ms: Double) -> String {
        let clamped = max(0, ms)
        if clamped < 1000 {
            return String(format: "%.0fms", clamped)
        }
        return String(format: "%.1fs", clamped / 1000.0)
    }

    public static func formatUSD(_ amount: Double) -> String {
        let clamped = max(0, amount)
        if clamped <= 0 {
            return "$0.00"
        }
        if clamped < 0.01 {
            return String(format: "$%.4f", clamped)
        }
        if clamped >= 1000 {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.minimumFractionDigits = 2
            formatter.maximumFractionDigits = 2
            let formatted = formatter.string(from: NSNumber(value: clamped)) ?? String(format: "%.2f", clamped)
            return "$\(formatted)"
        }
        return String(format: "$%.2f", clamped)
    }
}
