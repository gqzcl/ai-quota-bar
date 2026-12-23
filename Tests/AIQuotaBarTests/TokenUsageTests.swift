import Foundation
import Testing
@testable import AIQuotaCore

@Suite("Local Token Usage Tests")
struct TokenUsageTests {

    private func makeDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0, calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: - Antigravity Transcript Parser

    @Test("AGY splits effort suffixes and falls back to antigravity")
    func agyModelEffortSplit() {
        let r1 = LocalTokenUsageParser.splitAntigravityModelEffort("gemini-4-neon-high")
        #expect(r1.model == "gemini-4-neon")
        #expect(r1.effort == "high")

        let r2 = LocalTokenUsageParser.splitAntigravityModelEffort("gemini-4-hydrogen-tiered-xhigh")
        #expect(r2.model == "gemini-4-hydrogen-tiered")
        #expect(r2.effort == "xhigh")

        let r3 = LocalTokenUsageParser.splitAntigravityModelEffort("gemini-helium")
        #expect(r3.model == "gemini-helium")
        #expect(r3.effort == nil)

        let r4 = LocalTokenUsageParser.splitAntigravityModelEffort("   ")
        #expect(r4.model == "antigravity")
        #expect(r4.effort == nil)
    }

    @Test("AGY transcript deduplicates step_index and ignores non-model or incomplete lines")
    func agyTranscriptParsing() {
        let jsonl = """
        {"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","created_at":"2026-12-23T10:00:00Z","content":"hi"}
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-23T10:00:05Z","model":"gemini-4-neon-high","input_tokens":1000,"cache_read_tokens":200,"output_tokens":50}
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-23T10:00:05Z","model":"gemini-4-neon-high","input_tokens":1200,"cache_read_tokens":300,"output_tokens":150}
        {"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-23T10:01:00Z","model":"","input_tokens":500,"output_tokens":100}
        {"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-23T10:02:00Z","model":"gemini-helium-low","input_tokens":100}
        {"step_index":4,"source":"SYSTEM","type":"NOTICE","created_at":"2026-12-23T10:03:00Z","input_tokens":100,"output_tokens":20}
        """.data(using: .utf8)!

        let events = LocalTokenUsageParser.parseAntigravityTranscript(data: jsonl, conversationId: "app:conv-1")
        #expect(events.count == 2)

        #expect(events[0].id == "agy:app:conv-1:1")
        #expect(events[0].model == "gemini-4-neon")
        #expect(events[0].effort == "high")
        #expect(events[0].inputTokens == 1200)
        #expect(events[0].cacheReadTokens == 300)
        #expect(events[0].outputTokens == 150)
        #expect(events[0].totalTokens == 1650)

        #expect(events[1].id == "agy:app:conv-1:2")
        #expect(events[1].model == "antigravity")
        #expect(events[1].cacheReadTokens == 0)
        #expect(events[1].totalTokens == 600)
    }

    // MARK: - Codex Rollout Parser

    @Test("Codex counts token_usage_record + paired token_count once and subtracts cache from input")
    func codexRecordAndPairedTokenCountDeduplication() {
        let jsonl = """
        {"timestamp":"2026-12-23T15:25:00.000Z","type":"session_meta","payload":{"id":"sess-1"}}
        {"timestamp":"2026-12-23T15:25:01.000Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-23T15:25:15.146Z","type":"token_usage_record","payload":{"session_id":"sess-1","response_id":"resp_1","model":"gpt-6.3-astra","usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40},"thread_token_usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40}}}
        {"timestamp":"2026-12-23T15:25:16.099Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40},"last_token_usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40}}}}
        {"timestamp":"2026-12-23T15:25:20.000Z","type":"token_usage_record","payload":{"session_id":"sess-1","response_id":"resp_1","model":"gpt-6.3-astra","usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40}}}
        {"timestamp":"2026-12-23T15:25:30.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40},"last_token_usage":{"input_tokens":16578,"cached_input_tokens":11136,"cache_write_input_tokens":1000,"output_tokens":111,"reasoning_output_tokens":40}}}}
        """.data(using: .utf8)!

        let events = LocalTokenUsageParser.parseCodexRollout(data: jsonl, fallbackSessionId: "fallback")
        #expect(events.count == 1)

        let e = events[0]
        #expect(e.id == "codex:sess-1:resp_1")
        #expect(e.model == "gpt-6.3-astra")
        #expect(e.inputTokens == 16578 - 11136 - 1000)
        #expect(e.cacheReadTokens == 11136)
        #expect(e.cacheWriteTokens == 1000)
        #expect(e.outputTokens == 111)
        #expect(e.reasoningTokens == 40)
        #expect(e.totalTokens == 16578 + 111)
    }

    @Test("Codex legacy token_count handles duplicate snapshots, fork zero last, and counter reset")
    func codexLegacyTokenCountAndCompaction() {
        let jsonl = """
        {"timestamp":"2026-12-20T10:00:00Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-5.4-codex"}}}
        {"timestamp":"2026-12-20T10:00:01Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100}}}}
        {"timestamp":"2026-12-20T10:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":200,"output_tokens":100}}}}
        {"timestamp":"2026-12-20T10:00:03Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":5000,"cached_input_tokens":1000,"output_tokens":500},"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0}}}}
        {"timestamp":"2026-12-20T10:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":2000,"cached_input_tokens":500,"output_tokens":200}}}}
        {"timestamp":"2026-12-20T10:02:00Z","type":"compacted","payload":{"compaction_response_id":"cmp_1","latest_token_usage_record":{"session_id":"fb","model":"gpt-5.4-codex","usage":{"input_tokens":300,"cached_input_tokens":100,"output_tokens":50}}}}
        {"timestamp":"2026-12-20T10:02:01Z","type":"compacted","payload":{"compaction_response_id":"cmp_1","latest_token_usage_record":{"session_id":"fb","model":"gpt-5.4-codex","usage":{"input_tokens":300,"cached_input_tokens":100,"output_tokens":50}}}}
        """.data(using: .utf8)!

        let events = LocalTokenUsageParser.parseCodexRollout(data: jsonl, fallbackSessionId: "fb")
        #expect(events.count == 3)
        #expect(events[0].model == "gpt-5.4-codex")
        #expect(events[0].totalTokens == 1100)
        // Reset counter (2000 < 5000) without last_token_usage takes total
        #expect(events[1].totalTokens == 2200)
        // Compaction counted once
        #expect(events[2].id == "codex:fb:cmp_1")
        #expect(events[2].totalTokens == 350)
    }

    // MARK: - Aggregator & Filters

    @Test("TokenUsageAggregator filters today, 7d, thisMonth, custom dates and custom models")
    func aggregatorRangesAndModelFilters() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = makeDate(2026, 12, 24, 15, 0, calendar: cal)

        let events = [
            TokenUsageEvent(id: "e1", source: .codex, timestamp: makeDate(2026, 12, 24, 9, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 100, cacheReadTokens: 100, outputTokens: 50),
            TokenUsageEvent(id: "e2", source: .antigravity, timestamp: makeDate(2026, 12, 20, 14, 0, calendar: cal), model: "gemini-4-neon", inputTokens: 200, cacheReadTokens: 0, outputTokens: 100),
            TokenUsageEvent(id: "e3", source: .antigravity, timestamp: makeDate(2026, 12, 5, 11, 0, calendar: cal), model: "gemini-helium", inputTokens: 400, cacheReadTokens: 100, outputTokens: 100),
            TokenUsageEvent(id: "e4", source: .codex, timestamp: makeDate(2026, 11, 28, 20, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 1000, cacheReadTokens: 0, outputTokens: 200)
        ]

        // Today
        let todayReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .today, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(todayReport.totals.totalTokens == 250)
        #expect(todayReport.availableModels == ["gemini-4-neon", "gemini-helium", "gpt-6.3-astra"])

        // 7 days (Dec 18..Dec 24)
        let sevenDayReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .last7Days, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(sevenDayReport.totals.totalTokens == 550)
        #expect(sevenDayReport.daily.count == 7)

        // This month (Dec 1..Dec 24)
        let monthReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .thisMonth, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(monthReport.totals.totalTokens == 1150)

        // Custom reversed date range (Dec 10 23:00..Nov 27 00:00 -> normalized to Nov 27 00:00..Dec 10 23:59)
        let customFilter = TokenUsageFilter(
            preset: .custom,
            customStartDate: makeDate(2026, 12, 10, 23, 0, calendar: cal),
            customEndDate: makeDate(2026, 11, 27, 0, 0, calendar: cal),
            now: now,
            calendar: cal
        )
        let customReport = TokenUsageAggregator.buildReport(events: events, filter: customFilter, now: now, calendar: cal)
        #expect(customReport.totals.totalTokens == 1800)
        #expect(customReport.trendGranularity == .daily)

        // Custom model keyword filter (comma-separated, case-insensitive)
        var kwFilter = TokenUsageFilter(preset: .custom, customStartDate: makeDate(2026, 11, 1, 0, 0, calendar: cal), customEndDate: makeDate(2026, 12, 31, 23, 0, calendar: cal), now: now, calendar: cal)
        kwFilter.customModelQuery = "NEON, ASTRA"
        let kwReport = TokenUsageAggregator.buildReport(events: events, filter: kwFilter, now: now, calendar: cal)
        #expect(kwReport.totals.totalTokens == 250 + 300 + 1200)
        #expect(kwReport.availableModels.count == 3)

        // Source + multi-select model filter
        var srcFilter = TokenUsageFilter(preset: .thisMonth, now: now, calendar: cal)
        srcFilter.sources = [.antigravity]
        srcFilter.selectedModels = ["gemini-helium"]
        let srcReport = TokenUsageAggregator.buildReport(events: events, filter: srcFilter, now: now, calendar: cal)
        #expect(srcReport.totals.totalTokens == 600)

        // Quick summaries
        let codexSummary = TokenUsageAggregator.quickSummary(events: events, source: .codex, now: now, calendar: cal)
        #expect(codexSummary.todayTokens == 250)
        #expect(codexSummary.last7DaysTokens == 250)
        #expect(codexSummary.thisMonthTokens == 250)

        let agySummary = TokenUsageAggregator.quickSummary(events: events, source: .antigravity, now: now, calendar: cal)
        #expect(agySummary.todayTokens == 0)
        #expect(agySummary.last7DaysTokens == 300)
        #expect(agySummary.thisMonthTokens == 900)
    }

    @Test("TokenUsageAggregator supports recentHours preset and hour-level custom ranges")
    func aggregatorRecentHoursAndHourlyCustom() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = makeDate(2026, 12, 24, 10, 30, calendar: cal)

        let events = [
            // 10:30 (exactly now) -> 100
            TokenUsageEvent(id: "h1", source: .codex, timestamp: makeDate(2026, 12, 24, 10, 30, calendar: cal), model: "gpt-6.3-astra", inputTokens: 80, outputTokens: 20),
            // 06:00 (4.5h ago) -> 200
            TokenUsageEvent(id: "h2", source: .codex, timestamp: makeDate(2026, 12, 24, 6, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 150, outputTokens: 50),
            // 05:29 (5h 1m ago) -> 400
            TokenUsageEvent(id: "h3", source: .antigravity, timestamp: makeDate(2026, 12, 24, 5, 29, calendar: cal), model: "gemini-4-neon", inputTokens: 300, outputTokens: 100),
            // 04:59 -> 800
            TokenUsageEvent(id: "h4", source: .antigravity, timestamp: makeDate(2026, 12, 24, 4, 59, calendar: cal), model: "gemini-4-neon", inputTokens: 600, outputTokens: 200)
        ]

        // Recent 5 hours (05:30 .. 10:30] -> includes h1 + h2
        let recent5 = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .recentHours, recentHours: 5, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(recent5.totals.totalTokens == 300)
        #expect(recent5.trendGranularity == .hourly)
        #expect(recent5.daily.count == 6)

        // Clamping recentHours (0 -> 1h, 500 -> 168h)
        let clampedLow = TokenUsageFilter(preset: .recentHours, recentHours: 0, now: now, calendar: cal)
        #expect(clampedLow.recentHours == 1)
        let clampedHigh = TokenUsageFilter(preset: .recentHours, recentHours: 500, now: now, calendar: cal)
        #expect(clampedHigh.recentHours == 168)
        let clampedHighReport = TokenUsageAggregator.buildReport(events: events, filter: clampedHigh, now: now, calendar: cal)
        #expect(clampedHighReport.trendGranularity == .daily)

        // Custom hour-level range: 05:00 ~ 06:00 (covers [05:00, 07:00)) -> includes h2 + h3
        let customHours = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(
                preset: .custom,
                customStartDate: makeDate(2026, 12, 24, 5, 45, calendar: cal),
                customEndDate: makeDate(2026, 12, 24, 6, 10, calendar: cal),
                now: now,
                calendar: cal
            ),
            now: now,
            calendar: cal
        )
        #expect(customHours.totals.totalTokens == 600)
        #expect(customHours.trendGranularity == .hourly)
        #expect(customHours.daily.count == 2)

        // Same-hour reversed range 06:00 ~ 06:00 -> covers [06:00, 07:00) -> h2 only
        let singleHour = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(
                preset: .custom,
                customStartDate: makeDate(2026, 12, 24, 6, 59, calendar: cal),
                customEndDate: makeDate(2026, 12, 24, 6, 0, calendar: cal),
                now: now,
                calendar: cal
            ),
            now: now,
            calendar: cal
        )
        #expect(singleHour.totals.totalTokens == 200)
        #expect(singleHour.trendGranularity == .hourly)
        #expect(singleHour.daily.count == 1)
    }

    // MARK: - Incremental Disk Cache Scanner

    @Test("LocalTokenUsageScanner scans, caches, invalidates on edit, and prunes deleted files")
    func scannerIncrementalCache() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("ai-quota-token-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let codexDir = tmpRoot.appendingPathComponent(".codex/sessions/2026/12/24", isDirectory: true)
        let agyLogsDir = tmpRoot.appendingPathComponent(".gemini/antigravity/brain/conv-a/.system_generated/logs", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: agyLogsDir, withIntermediateDirectories: true)

        let codexFile = codexDir.appendingPathComponent("rollout-1.jsonl")
        let agyFile = agyLogsDir.appendingPathComponent("transcript_full.jsonl")
        let cacheURL = tmpRoot.appendingPathComponent("token_usage_cache.json")

        let codexLine1 = """
        {"timestamp":"2026-12-24T01:00:00Z","type":"token_usage_record","payload":{"session_id":"s1","response_id":"r1","model":"gpt-6.3-astra","usage":{"input_tokens":100,"cached_input_tokens":20,"output_tokens":30}}}
        """
        let agyLine1 = """
        {"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-24T01:05:00Z","model":"gemini-4-neon-high","input_tokens":200,"cache_read_tokens":50,"output_tokens":40}
        """
        try codexLine1.write(to: codexFile, atomically: true, encoding: .utf8)
        try agyLine1.write(to: agyFile, atomically: true, encoding: .utf8)

        // First scan writes cache
        let first = LocalTokenUsageScanner.scan(cacheURL: cacheURL, homeDirectory: tmpRoot.path)
        #expect(first.codexFileCount == 1)
        #expect(first.antigravityFileCount == 1)
        #expect(first.events.count == 2)
        #expect(fm.fileExists(atPath: cacheURL.path))

        // Second scan hits cache
        let second = LocalTokenUsageScanner.scan(cacheURL: cacheURL, homeDirectory: tmpRoot.path)
        #expect(second.events.count == 2)

        // Modify codex file -> cache invalidates for that file
        let codexLine2 = codexLine1 + "\n" + """
        {"timestamp":"2026-12-24T01:10:00Z","type":"token_usage_record","payload":{"session_id":"s1","response_id":"r2","model":"gpt-6.3-astra","usage":{"input_tokens":300,"cached_input_tokens":0,"output_tokens":50}}}
        """
        try codexLine2.write(to: codexFile, atomically: true, encoding: .utf8)
        let third = LocalTokenUsageScanner.scan(cacheURL: cacheURL, homeDirectory: tmpRoot.path)
        #expect(third.events.count == 3)

        // Delete agy file -> cache prunes deleted entry
        try fm.removeItem(at: agyFile)
        let fourth = LocalTokenUsageScanner.scan(cacheURL: cacheURL, homeDirectory: tmpRoot.path)
        #expect(fourth.codexFileCount == 1)
        #expect(fourth.antigravityFileCount == 0)
        #expect(fourth.events.count == 2)
    }
}
