import Foundation

public enum TokenUsageAggregator {
    public static func buildReport(
        events: [TokenUsageEvent],
        filter: TokenUsageFilter,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> TokenUsageReport {
        // Compute available models from the full event list so users can always toggle back
        var allModelsSet = Set<String>()
        var modelsBySourceSet: [TokenSource: Set<String>] = [:]
        for event in events {
            allModelsSet.insert(event.model)
            modelsBySourceSet[event.source, default: []].insert(event.model)
        }
        let availableModels = allModelsSet.sorted()
        var availableModelsBySource: [TokenSource: [String]] = [:]
        for (source, models) in modelsBySourceSet {
            availableModelsBySource[source] = models.sorted()
        }

        let (start, endExclusive) = filter.effectiveDateRange(now: now, calendar: calendar)
        let spanSeconds = endExclusive.timeIntervalSince(start)
        let granularity: TrendGranularity = spanSeconds <= (48 * 3600 + 60) ? .hourly : .daily

        var totals = TokenTotals.zero
        var bySource: [TokenSource: TokenTotals] = [:]
        var byModelMap: [String: ModelTokenBreakdown] = [:]
        var trendMap: [Date: TokenTotals] = [:]

        for event in events {
            guard event.timestamp >= start && event.timestamp < endExclusive else { continue }
            guard filter.matchesSource(event.source) else { continue }
            guard filter.matchesModel(event.model) else { continue }

            totals.add(event)
            bySource[event.source, default: .zero].add(event)

            let modelKey = "\(event.source.rawValue):\(event.model)"
            if var existing = byModelMap[modelKey] {
                existing.totals.add(event)
                byModelMap[modelKey] = existing
            } else {
                var t = TokenTotals.zero
                t.add(event)
                byModelMap[modelKey] = ModelTokenBreakdown(source: event.source, model: event.model, totals: t)
            }

            let bucketDate = granularity == .hourly
                ? TokenUsageFilter.truncateToHour(event.timestamp, calendar: calendar)
                : calendar.startOfDay(for: event.timestamp)
            trendMap[bucketDate, default: .zero].add(event)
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

        var daily: [DailyTokenBucket] = []
        if granularity == .hourly {
            var cursor = TokenUsageFilter.truncateToHour(start, calendar: calendar)
            var safetyCount = 0
            while cursor < endExclusive && safetyCount < 60 {
                daily.append(DailyTokenBucket(
                    id: hourKey(for: cursor, calendar: calendar),
                    date: cursor,
                    totals: trendMap[cursor] ?? .zero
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
                        totals: trendMap[cursor] ?? .zero
                    ))
                    guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
                    cursor = next
                }
            } else {
                daily = trendMap.keys.sorted().map { date in
                    DailyTokenBucket(
                        id: dayKey(for: date, calendar: calendar),
                        date: date,
                        totals: trendMap[date] ?? .zero
                    )
                }
            }
        }

        return TokenUsageReport(
            totals: totals,
            byModel: byModel,
            bySource: bySource,
            daily: daily,
            trendGranularity: granularity,
            availableModels: availableModels,
            availableModelsBySource: availableModelsBySource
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
