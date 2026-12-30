import Foundation

public enum TokenUsageAggregator {
    public static func buildReport(
        events: [TokenUsageEvent],
        filter: TokenUsageFilter,
        pricingOverrides: [String: ModelPrice] = [:],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TokenUsageReport {
        // Compute available models and hosts from the full event list so users can always toggle back
        var allModelsSet = Set<String>()
        var modelsBySourceSet: [TokenSource: Set<String>] = [:]
        var hostNamesById: [String: String] = [:]
        for event in events {
            allModelsSet.insert(event.model)
            modelsBySourceSet[event.source, default: []].insert(event.model)
            let hid = event.effectiveHostId
            if hostNamesById[hid] == nil || hid == TokenHostIdentity.localId {
                hostNamesById[hid] = event.effectiveHostName
            }
        }
        let availableModels = allModelsSet.sorted()
        var availableModelsBySource: [TokenSource: [String]] = [:]
        for (source, models) in modelsBySourceSet {
            availableModelsBySource[source] = models.sorted()
        }
        let availableHosts: [TokenHostOption] = hostNamesById
            .map { TokenHostOption(id: $0.key, name: $0.value) }
            .sorted { lhs, rhs in
                if lhs.id == TokenHostIdentity.localId { return true }
                if rhs.id == TokenHostIdentity.localId { return false }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        let (start, endExclusive) = filter.effectiveDateRange(now: now, calendar: calendar)
        let spanSeconds = endExclusive.timeIntervalSince(start)
        let granularity: TrendGranularity = spanSeconds <= (48 * 3600 + 60) ? .hourly : .daily

        var totals = TokenTotals.zero
        var bySource: [TokenSource: TokenTotals] = [:]
        var byHost: [String: TokenTotals] = [:]
        var byModelMap: [String: ModelTokenBreakdown] = [:]
        var trendMap: [Date: TokenTotals] = [:]
        var trendModelMap: [Date: [String: BucketModelSegment]] = [:]

        for event in events {
            guard event.timestamp >= start && event.timestamp < endExclusive else { continue }
            guard filter.matchesSource(event.source) else { continue }
            guard filter.matchesHost(event.effectiveHostId) else { continue }
            guard filter.matchesModel(event.model) else { continue }

            let costInfo = ModelPricingCatalog.estimateCost(for: event, overrides: pricingOverrides)

            totals.add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)
            bySource[event.source, default: .zero].add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)
            byHost[event.effectiveHostId, default: .zero].add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)

            let modelKey = "\(event.source.rawValue):\(event.model)"
            if var existing = byModelMap[modelKey] {
                existing.totals.add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)
                byModelMap[modelKey] = existing
            } else {
                var t = TokenTotals.zero
                t.add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)
                byModelMap[modelKey] = ModelTokenBreakdown(source: event.source, model: event.model, totals: t)
            }

            let bucketDate = granularity == .hourly
                ? TokenUsageFilter.truncateToHour(event.timestamp, calendar: calendar)
                : calendar.startOfDay(for: event.timestamp)
            trendMap[bucketDate, default: .zero].add(event, costUSD: costInfo?.costUSD, savedUSD: costInfo?.savedUSD)

            var bucketModels = trendModelMap[bucketDate] ?? [:]
            if var seg = bucketModels[modelKey] {
                seg.tokens += event.totalTokens
                bucketModels[modelKey] = seg
            } else {
                bucketModels[modelKey] = BucketModelSegment(source: event.source, model: event.model, tokens: event.totalTokens)
            }
            trendModelMap[bucketDate] = bucketModels
        }

        let byModel = byModelMap.values.sorted { lhs, rhs in
            if lhs.totals.totalTokens != rhs.totals.totalTokens {
                return lhs.totals.totalTokens > rhs.totals.totalTokens
            }
            if lhs.model != rhs.model {
                return lhs.model < rhs.model
            }
            return lhs.source.rawValue < rhs.source.rawValue
        }

        var modelRank: [String: Int] = [:]
        for (idx, item) in byModel.enumerated() {
            modelRank[item.id] = idx
        }

        func sortedSegments(for date: Date) -> [BucketModelSegment] {
            guard let map = trendModelMap[date] else { return [] }
            return map.values
                .filter { $0.tokens > 0 }
                .sorted { lhs, rhs in
                    let lRank = modelRank[lhs.id] ?? Int.max
                    let rRank = modelRank[rhs.id] ?? Int.max
                    if lRank != rRank { return lRank < rRank }
                    return lhs.tokens > rhs.tokens
                }
        }

        var daily: [DailyTokenBucket] = []
        if granularity == .hourly {
            var cursor = TokenUsageFilter.truncateToHour(start, calendar: calendar)
            var safetyCount = 0
            while cursor < endExclusive && safetyCount < 60 {
                daily.append(DailyTokenBucket(
                    id: hourKey(for: cursor, calendar: calendar),
                    date: cursor,
                    totals: trendMap[cursor] ?? .zero,
                    byModel: sortedSegments(for: cursor)
                ))
                guard let next = calendar.date(byAdding: .hour, value: 1, to: cursor), next > cursor else { break }
                cursor = next
                safetyCount += 1
            }
        } else {
            let daySpan = calendar.dateComponents([.day], from: start, to: endExclusive).day ?? 1
            if daySpan <= 31 {
                var cursor = calendar.startOfDay(for: start)
                while cursor < endExclusive {
                    daily.append(DailyTokenBucket(
                        id: dayKey(for: cursor, calendar: calendar),
                        date: cursor,
                        totals: trendMap[cursor] ?? .zero,
                        byModel: sortedSegments(for: cursor)
                    ))
                    guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
                    cursor = next
                }
            } else {
                daily = trendMap.keys.sorted().map { date in
                    DailyTokenBucket(
                        id: dayKey(for: date, calendar: calendar),
                        date: date,
                        totals: trendMap[date] ?? .zero,
                        byModel: sortedSegments(for: date)
                    )
                }
            }
        }

        let rawElapsed: TimeInterval
        if start < now && endExclusive > now {
            rawElapsed = now.timeIntervalSince(start)
        } else {
            rawElapsed = endExclusive.timeIntervalSince(start)
        }
        let elapsedSeconds = max(60.0, rawElapsed)

        return TokenUsageReport(
            totals: totals,
            byModel: byModel,
            bySource: bySource,
            byHost: byHost,
            daily: daily,
            trendGranularity: granularity,
            elapsedSeconds: elapsedSeconds,
            availableModels: availableModels,
            availableModelsBySource: availableModelsBySource,
            availableHosts: availableHosts
        )
    }

    public static func quickSummary(
        events: [TokenUsageEvent],
        source: TokenSource,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ProviderQuickTokenSummary {
        let todayStart = calendar.startOfDay(for: now)
        let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: todayStart) ?? todayStart.addingTimeInterval(86400)
        let sevenDaysStart = calendar.date(byAdding: .day, value: -6, to: todayStart) ?? todayStart.addingTimeInterval(-6 * 86400)
        let monthComps = calendar.dateComponents([.year, .month], from: now)
        let monthStart = calendar.date(from: monthComps) ?? todayStart

        var todaySum = 0
        var sevenDaySum = 0
        var monthSum = 0

        for event in events where event.source == source && event.timestamp < tomorrowStart {
            let tokens = event.totalTokens
            if event.timestamp >= todayStart {
                todaySum += tokens
            }
            if event.timestamp >= sevenDaysStart {
                sevenDaySum += tokens
            }
            if event.timestamp >= monthStart {
                monthSum += tokens
            }
        }

        return ProviderQuickTokenSummary(
            todayTokens: todaySum,
            last7DaysTokens: sevenDaySum,
            thisMonthTokens: monthSum
        )
    }

    private static func dayKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func hourKey(for date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour], from: date)
        return String(format: "%04d-%02d-%02d %02d:00", c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0)
    }
}
