import Foundation
import SQLite3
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

    @Test("TokenUsageAggregator populates per-bucket model segments ordered by global usage")
    func aggregatorStackedModelSegments() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = makeDate(2026, 12, 24, 15, 0, calendar: cal)

        let events = [
            // Day 24: model B (600) + model A (200)
            TokenUsageEvent(id: "s1", source: .antigravity, timestamp: makeDate(2026, 12, 24, 10, 0, calendar: cal), model: "gemini-4-neon", inputTokens: 500, outputTokens: 100),
            TokenUsageEvent(id: "s2", source: .codex, timestamp: makeDate(2026, 12, 24, 11, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 150, outputTokens: 50),
            // Day 23: model A (1000) -> global order must be A (1200) before B (600)
            TokenUsageEvent(id: "s3", source: .codex, timestamp: makeDate(2026, 12, 23, 14, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 800, outputTokens: 200),
            // Day 24 hour 10 also has model A (50) -> wait keep clean: extra event at hour 10
            TokenUsageEvent(id: "s4", source: .codex, timestamp: makeDate(2026, 12, 24, 10, 30, calendar: cal), model: "gpt-6.3-astra", inputTokens: 40, outputTokens: 10)
        ]

        // Daily view (7 days)
        let dailyReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .last7Days, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(dailyReport.byModel.map(\.model) == ["gpt-6.3-astra", "gemini-4-neon"])
        let day24 = dailyReport.daily.first { $0.id == "2026-12-24" }
        #expect(day24 != nil)
        // Global rank puts gpt-6.3-astra first even though on day 24 gemini-4-neon has more tokens (600 vs 250)
        #expect(day24?.byModel.map(\.model) == ["gpt-6.3-astra", "gemini-4-neon"])
        #expect(day24?.byModel.map(\.tokens) == [250, 600])
        #expect(day24?.byModel.reduce(0) { $0 + $1.tokens } == day24?.totals.totalTokens)

        // Hourly view (today)
        let hourlyReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .today, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        let hour10 = hourlyReport.daily.first { $0.id == "2026-12-24 10:00" }
        #expect(hour10 != nil)
        #expect(hour10?.byModel.map(\.model) == ["gemini-4-neon", "gpt-6.3-astra"])
        #expect(hour10?.byModel.map(\.tokens) == [600, 50])
        #expect(hour10?.byModel.reduce(0) { $0 + $1.tokens } == hour10?.totals.totalTokens)
    }

    // MARK: - Protobuf Step Timing & Rates

    private func encodeVarint(_ value: UInt64) -> [UInt8] {
        var v = value
        var bytes: [UInt8] = []
        repeat {
            var b = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { b |= 0x80 }
            bytes.append(b)
        } while v != 0
        return bytes
    }

    private func encodeLengthDelimited(fieldNumber: Int, payload: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.append(contentsOf: encodeVarint(UInt64((fieldNumber << 3) | 2)))
        bytes.append(contentsOf: encodeVarint(UInt64(payload.count)))
        bytes.append(contentsOf: payload)
        return bytes
    }

    private func encodeTimestampField(fieldNumber: Int, seconds: UInt64, nanos: UInt64) -> [UInt8] {
        var inner: [UInt8] = []
        inner.append(contentsOf: encodeVarint(UInt64((1 << 3) | 0)))
        inner.append(contentsOf: encodeVarint(seconds))
        inner.append(contentsOf: encodeVarint(UInt64((2 << 3) | 0)))
        inner.append(contentsOf: encodeVarint(nanos))
        return encodeLengthDelimited(fieldNumber: fieldNumber, payload: inner)
    }

    @Test("AntigravityTimingReader parses CortexStepMetadata timestamps into durationMs and ttftMs")
    func agyStepMetadataTimingProtobuf() {
        var pb: [UInt8] = []
        // field 1: created_at = 1800000000.100s
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 1, seconds: 1_800_000_000, nanos: 100_000_000))
        // field 6: viewable_at = 1800000001.600s -> TTFT = 1500ms
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 6, seconds: 1_800_000_001, nanos: 600_000_000))
        // field 7: finished_generating_at = 1800000004.100s -> duration = 4000ms
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 7, seconds: 1_800_000_004, nanos: 100_000_000))

        let timing = AntigravityTimingReader.parseStepMetadataProtobuf(Data(pb))
        #expect(timing != nil)
        #expect(timing?.durationMs == 4000)
        #expect(timing?.ttftMs == 1500)
    }

    @Test("TokenUsageAggregator computes burn rates and AGY-only output generation speed")
    func aggregatorRatesAndTTFT() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        // Today at 04:00 -> elapsedSeconds for .today is 4 hours (14400s)
        let now = makeDate(2026, 12, 24, 4, 0, calendar: cal)

        let events = [
            // AGY event with timing: 400 output tokens in 2000ms -> 200 tok/s, TTFT = 800ms
            TokenUsageEvent(
                id: "t1",
                source: .antigravity,
                timestamp: makeDate(2026, 12, 24, 1, 0, calendar: cal),
                model: "gemini-4-neon",
                inputTokens: 1600,
                outputTokens: 400,
                durationMs: 2000,
                ttftMs: 800
            ),
            // Codex event without timing: must NOT dilute AGY's outputTokensPerSecond
            TokenUsageEvent(
                id: "t2",
                source: .codex,
                timestamp: makeDate(2026, 12, 24, 2, 0, calendar: cal),
                model: "gpt-6.3-astra",
                inputTokens: 1000,
                outputTokens: 1000
            ),
            // AGY event with timing: 200 output tokens in 2000ms, TTFT = 1200ms
            // Combined timed: 600 / 4.0s = 150 tok/s, avg TTFT = 1000ms
            TokenUsageEvent(
                id: "t3",
                source: .antigravity,
                timestamp: makeDate(2026, 12, 24, 3, 0, calendar: cal),
                model: "gemini-4-neon",
                inputTokens: 1800,
                outputTokens: 200,
                durationMs: 2000,
                ttftMs: 1200
            )
        ]

        // Total = 2000 + 2000 + 2000 = 6000 over 4h -> 1500/h, 25/m
        let todayReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .today, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(abs(todayReport.elapsedSeconds - 14400) < 1)
        #expect(abs(todayReport.tokensPerHour - 1500) < 0.01)
        #expect(abs(todayReport.tokensPerMinute - 25) < 0.01)
        #expect(abs((todayReport.totals.outputTokensPerSecond ?? 0) - 150) < 0.01)
        #expect(abs((todayReport.totals.averageTTFTMs ?? 0) - 1000) < 0.01)

        // Historical custom range 01:00 ~ 02:00 (2h span) -> t1 + t2 = 4000 / 2h = 2000/h
        let customReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(
                preset: .custom,
                customStartDate: makeDate(2026, 12, 24, 1, 0, calendar: cal),
                customEndDate: makeDate(2026, 12, 24, 2, 0, calendar: cal),
                now: now,
                calendar: cal
            ),
            now: now,
            calendar: cal
        )
        #expect(abs(customReport.elapsedSeconds - 7200) < 1)
        #expect(abs(customReport.tokensPerHour - 2000) < 0.01)
        #expect(abs((customReport.totals.outputTokensPerSecond ?? 0) - 200) < 0.01)
    }

    @Test("AntigravityTimingReader opens closed WAL database without SQLITE_CANTOPEN")
    func agyTimingReaderOpensClosedWALDatabase() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ai-quota-wal-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let dbPath = tmpDir.appendingPathComponent("conv.db").path

        var pb: [UInt8] = []
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 1, seconds: 1_800_000_000, nanos: 0))
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 6, seconds: 1_800_000_001, nanos: 250_000_000))
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 7, seconds: 1_800_000_005, nanos: 0))

        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);", nil, nil, nil) == SQLITE_OK)

        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "INSERT INTO steps (idx, metadata) VALUES (7, ?)", -1, &stmt, nil) == SQLITE_OK)
        pb.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(pb.count), nil)
        }
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        // After clean close, -wal/-shm are gone while the DB header remains marked WAL
        let timings = AntigravityTimingReader.readStepTimings(dbPath: dbPath)
        #expect(timings[7]?.durationMs == 5000)
        #expect(timings[7]?.ttftMs == 1250)
    }

    @Test("Codex two-tier timing uses task_complete for single-step turns and excludes tool runtime on multi-step turns")
    func codexTwoTierTimingSingleAndMultiStep() {
        let jsonl = """
        {"timestamp":"2026-12-24T10:00:00.000Z","type":"session_meta","payload":{"id":"sess-t"}}
        {"timestamp":"2026-12-24T10:00:00.000Z","type":"turn_context","payload":{"turn_id":"turn-1","model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-24T10:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-1"}}
        {"timestamp":"2026-12-24T10:00:06.000Z","type":"token_usage_record","payload":{"session_id":"sess-t","turn_id":"turn-1","response_id":"r-single","model":"gpt-6.3-astra","usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":200}}}
        {"timestamp":"2026-12-24T10:00:06.100Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-1","duration_ms":4200,"time_to_first_token_ms":1100}}
        {"timestamp":"2026-12-24T10:01:00.000Z","type":"turn_context","payload":{"turn_id":"turn-2","model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-24T10:01:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"turn-2"}}
        {"timestamp":"2026-12-24T10:01:03.000Z","type":"response_item","payload":{"type":"function_call","name":"shell","call_id":"c1"}}
        {"timestamp":"2026-12-24T10:01:08.000Z","type":"response_item","payload":{"type":"function_call_output","call_id":"c1","output":"ok"}}
        {"timestamp":"2026-12-24T10:01:09.000Z","type":"token_usage_record","payload":{"session_id":"sess-t","turn_id":"turn-2","response_id":"r-step1","model":"gpt-6.3-astra","usage":{"input_tokens":600,"cached_input_tokens":0,"output_tokens":100}}}
        {"timestamp":"2026-12-24T10:01:12.000Z","type":"response_item","payload":{"type":"message","role":"assistant","content":"done"}}
        {"timestamp":"2026-12-24T10:01:13.000Z","type":"token_usage_record","payload":{"session_id":"sess-t","turn_id":"turn-2","response_id":"r-step2","model":"gpt-6.3-astra","usage":{"input_tokens":700,"cached_input_tokens":0,"output_tokens":150}}}
        {"timestamp":"2026-12-24T10:01:13.100Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"turn-2","duration_ms":13100,"time_to_first_token_ms":900}}
        """.data(using: .utf8)!

        let events = LocalTokenUsageParser.parseCodexRollout(data: jsonl, fallbackSessionId: "fb")
        #expect(events.count == 3)

        // Single-step turn uses exact task_complete duration_ms and time_to_first_token_ms
        #expect(events[0].id == "codex:sess-t:r-single")
        #expect(events[0].durationMs == 4200)
        #expect(events[0].ttftMs == 1100)

        // Multi-step turn step 1 ends at function_call (10:01:03), excluding tool execution (03..08) and late record (09)
        #expect(events[1].id == "codex:sess-t:r-step1")
        #expect(events[1].durationMs == 3000)
        #expect(events[1].ttftMs == nil)

        // Multi-step turn step 2 starts after previous call (10:01:09) and ends at its record (10:01:13) -> 4000ms
        #expect(events[2].id == "codex:sess-t:r-step2")
        #expect(events[2].durationMs == 4000)
        #expect(events[2].ttftMs == nil)
    }

    // MARK: - Model Pricing & API Cost Estimation

    @Test("ModelPricingCatalog normalizes suffixes, applies long-context tiers, and parses models.dev JSON")
    func modelPricingLookupAndCostEstimation() {
        // Direct lookup & suffix normalization
        #expect(ModelPricingCatalog.price(for: "gpt-6.3-astra")?.inputPerM == 8)
        #expect(ModelPricingCatalog.price(for: "gemini-helium")?.inputPerM == 1.5)
        #expect(ModelPricingCatalog.price(for: "gemini-4-neon-xhigh")?.inputPerM == 3)
        #expect(ModelPricingCatalog.price(for: "gemini-4-hydrogen-tiered")?.inputPerM == 1.5)
        #expect(ModelPricingCatalog.price(for: "unknown-experimental-model") == nil)

        // Standard context cost for gpt-6.3-astra: 100K in ($0.80) + 100K cache_read ($0.04) + 10K out ($0.40) = $1.24
        // Cache saved = 100K * (8 - 0.4) / 1M = $0.76
        let stdEvent = TokenUsageEvent(
            id: "c1",
            source: .codex,
            timestamp: Date(),
            model: "gpt-6.3-astra",
            inputTokens: 100_000,
            cacheReadTokens: 100_000,
            outputTokens: 10_000
        )
        let stdCost = ModelPricingCatalog.estimateCost(for: stdEvent)
        #expect(stdCost != nil)
        #expect(abs((stdCost?.costUSD ?? 0) - 1.24) < 0.0001)
        #expect(abs((stdCost?.savedUSD ?? 0) - 0.76) < 0.0001)

        // Long context (> 272k prompt) for gpt-6.3-astra: 100K in ($1.60) + 200K cache_read ($0.16) + 10K out ($0.60) = $2.36
        // Cache saved = 200K * (16 - 0.8) / 1M = $3.04
        let longEvent = TokenUsageEvent(
            id: "c2",
            source: .codex,
            timestamp: Date(),
            model: "gpt-6.3-astra",
            inputTokens: 100_000,
            cacheReadTokens: 200_000,
            outputTokens: 10_000
        )
        let longCost = ModelPricingCatalog.estimateCost(for: longEvent)
        #expect(abs((longCost?.costUSD ?? 0) - 2.36) < 0.0001)
        #expect(abs((longCost?.savedUSD ?? 0) - 3.04) < 0.0001)

        // Parse models.dev JSON payload
        let json = """
        {
          "openai": {
            "models": {
              "gpt-6.3-astra": {
                "cost": {
                  "input": 9,
                  "output": 45,
                  "cache_read": 0.45,
                  "cache_write": 11,
                  "tiers": [
                    { "input": 18, "output": 67.5, "cache_read": 0.9, "cache_write": 22, "tier": { "type": "context", "size": 272000 } }
                  ]
                }
              }
            }
          }
        }
        """.data(using: .utf8)!
        let parsed = ModelPricingCatalog.parseModelsDevJSON(json)
        #expect(parsed["gpt-6.3-astra"]?.inputPerM == 9)
        #expect(parsed["gpt-6.3-astra"]?.longContextThreshold == 272_000)
        #expect(parsed["gpt-6.3-astra"]?.overOutputPerM == 67.5)
        let overrideCost = ModelPricingCatalog.estimateCost(for: stdEvent, overrides: parsed)
        #expect(abs((overrideCost?.costUSD ?? 0) - (0.9 + 0.045 + 0.45)) < 0.0001)
    }

    @Test("TokenUsageAggregator aggregates API-equivalent costs, cache savings, and per-model hit rate")
    func aggregatorApiCostAndModelCacheHitRate() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = makeDate(2026, 12, 25, 12, 0, calendar: cal)

        let events = [
            // gemini-helium: input=1M ($1.50), cache_read=4M ($0.30), output=100K ($0.75) -> cost $2.55, saved $5.70, hit 80%
            TokenUsageEvent(
                id: "p1",
                source: .antigravity,
                timestamp: makeDate(2026, 12, 25, 10, 0, calendar: cal),
                model: "gemini-helium",
                inputTokens: 1_000_000,
                cacheReadTokens: 4_000_000,
                outputTokens: 100_000
            ),
            // unknown model -> unpriced
            TokenUsageEvent(
                id: "p2",
                source: .antigravity,
                timestamp: makeDate(2026, 12, 25, 11, 0, calendar: cal),
                model: "mystery-model-x",
                inputTokens: 500,
                cacheReadTokens: 500,
                outputTokens: 100
            )
        ]

        let report = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .today, now: now, calendar: cal),
            now: now,
            calendar: cal
        )

        #expect(report.totals.pricedRequestCount == 1)
        #expect(report.totals.unpricedRequestCount == 1)
        #expect(abs(report.totals.estimatedCostUSD - 2.55) < 0.0001)
        #expect(abs(report.totals.cacheSavedCostUSD - 5.70) < 0.0001)

        let helium = report.byModel.first { $0.model == "gemini-helium" }
        #expect(helium != nil)
        #expect(abs((helium?.totals.cacheHitRate ?? 0) - 0.80) < 0.0001)
        #expect(abs((helium?.totals.estimatedCostUSD ?? 0) - 2.55) < 0.0001)
        #expect(TokenFormatter.formatUSD(1234.56) == "$1,234.56")
        #expect(TokenFormatter.formatUSD(0.0042) == "$0.0042")
    }

    // MARK: - Remote SSH Host Sync & Filtering

    @Test("AppStorage saves and loads remote host configurations")
    func remoteHostStorageCRUD() throws {
        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory.appendingPathComponent("ai-quota-hosts-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpDir) }

        let storage = AppStorage(baseDirectory: tmpDir)
        #expect(storage.loadRemoteHosts().isEmpty)

        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
        let h1 = RemoteHostConfig(name: "MiniPC", sshTarget: "user@example-lan", port: 2222, isEnabled: true, createdAt: fixedDate)
        let h2 = RemoteHostConfig(name: "DevBox", sshTarget: "dev-box", port: 22, isEnabled: false, createdAt: fixedDate)
        try storage.saveRemoteHosts([h1, h2])

        let loaded = storage.loadRemoteHosts()
        #expect(loaded == [h1, h2])
    }

    @Test("RemoteTokenUsageScanner Python extractor matches Swift parser and supports incremental manifest")
    func remoteExtractorPythonScriptAndResponseMerge() throws {
        let fm = FileManager.default
        let tmpRoot = fm.temporaryDirectory.appendingPathComponent("ai-quota-remote-py-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tmpRoot) }

        let codexDir = tmpRoot.appendingPathComponent(".codex/sessions/2026/12/30", isDirectory: true)
        let agyLogsDir = tmpRoot.appendingPathComponent(".gemini/antigravity/brain/conv-r/.system_generated/logs", isDirectory: true)
        let agyConvsDir = tmpRoot.appendingPathComponent(".gemini/antigravity/conversations", isDirectory: true)
        try fm.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: agyLogsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: agyConvsDir, withIntermediateDirectories: true)

        let codexFile = codexDir.appendingPathComponent("rollout-r.jsonl")
        let codexJSONL = """
        {"timestamp":"2026-12-30T10:00:00.000Z","type":"session_meta","payload":{"id":"rs1"}}
        {"timestamp":"2026-12-30T10:00:00.000Z","type":"turn_context","payload":{"turn_id":"t1","model":"gpt-6.3-astra"}}
        {"timestamp":"2026-12-30T10:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"t1"}}
        {"timestamp":"2026-12-30T10:00:05.000Z","type":"token_usage_record","payload":{"session_id":"rs1","turn_id":"t1","response_id":"rr1","model":"gpt-6.3-astra","usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,"output_tokens":200,"reasoning_output_tokens":50},"thread_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,"output_tokens":200,"reasoning_output_tokens":50}}}
        {"timestamp":"2026-12-30T10:00:05.500Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,"output_tokens":200,"reasoning_output_tokens":50},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":100,"output_tokens":200,"reasoning_output_tokens":50}}}}
        {"timestamp":"2026-12-30T10:00:05.600Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","duration_ms":4100,"time_to_first_token_ms":900}}
        """
        try codexJSONL.write(to: codexFile, atomically: true, encoding: .utf8)

        let agyFile = agyLogsDir.appendingPathComponent("transcript_full.jsonl")
        let agyJSONL = """
        {"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","created_at":"2026-12-30T11:00:00Z","model":"gemini-4-neon-high","input_tokens":800,"cache_read_tokens":200,"output_tokens":150}
        """
        try agyJSONL.write(to: agyFile, atomically: true, encoding: .utf8)

        let dbPath = agyConvsDir.appendingPathComponent("conv-r.db").path
        var pb: [UInt8] = []
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 1, seconds: 1_800_000_000, nanos: 0))
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 6, seconds: 1_800_000_001, nanos: 500_000_000))
        pb.append(contentsOf: encodeTimestampField(fieldNumber: 7, seconds: 1_800_000_004, nanos: 0))
        var db: OpaquePointer?
        #expect(sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        #expect(sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);", nil, nil, nil) == SQLITE_OK)
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, "INSERT INTO steps (idx, metadata) VALUES (3, ?)", -1, &stmt, nil) == SQLITE_OK)
        pb.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(pb.count), nil)
        }
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
        sqlite3_finalize(stmt)
        sqlite3_close(db)

        func runPython(_ script: String) throws -> Data {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-"]
            let inPipe = Pipe()
            let outPipe = Pipe()
            let errPipe = Pipe()
            p.standardInput = inPipe
            p.standardOutput = outPipe
            p.standardError = errPipe
            try p.run()
            try inPipe.fileHandleForWriting.write(contentsOf: Data(script.utf8))
            try inPipe.fileHandleForWriting.close()
            let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                Issue.record("python3 failed: \(String(data: errData, encoding: .utf8) ?? "")")
            }
            #expect(p.terminationStatus == 0)
            return outData
        }

        let host = RemoteHostConfig(name: "MiniPC", sshTarget: "user@example-lan")
        let script1 = RemoteTokenUsageScanner.buildRemoteExtractorScript(
            manifestJSON: "{}",
            homeDirectoryOverride: tmpRoot.path
        )
        let out1 = try runPython(script1)
        let parsed1 = RemoteTokenUsageScanner.parseRemoteSyncResponse(data: out1, host: host, previousEntries: [:])
        #expect(parsed1 != nil)
        #expect(parsed1?.codexFiles == 1)
        #expect(parsed1?.agyFiles == 1)
        #expect(parsed1?.events.count == 2)

        let codexEv = parsed1?.events.first { $0.source == .codex }
        #expect(codexEv?.inputTokens == 300)
        #expect(codexEv?.cacheReadTokens == 600)
        #expect(codexEv?.cacheWriteTokens == 100)
        #expect(codexEv?.outputTokens == 200)
        #expect(codexEv?.durationMs == 4100)
        #expect(codexEv?.ttftMs == 900)
        #expect(codexEv?.hostId == host.hostKey)
        #expect(codexEv?.hostName == "MiniPC")

        let agyEv = parsed1?.events.first { $0.source == .antigravity }
        #expect(agyEv?.model == "gemini-4-neon")
        #expect(agyEv?.effort == "high")
        #expect(agyEv?.durationMs == 4000)
        #expect(agyEv?.ttftMs == 1500)

        // Second run with manifest should hit unchanged
        var manifest: [String: [Any]] = [:]
        for (path, entry) in parsed1!.entries {
            manifest[path] = [entry.fileSize, entry.modifiedAtEpoch]
        }
        let manifestStr = String(data: try JSONSerialization.data(withJSONObject: manifest), encoding: .utf8)!
        let script2 = RemoteTokenUsageScanner.buildRemoteExtractorScript(
            manifestJSON: manifestStr,
            homeDirectoryOverride: tmpRoot.path
        )
        let out2 = try runPython(script2)
        let root2 = try JSONSerialization.jsonObject(with: out2) as? [String: Any]
        #expect((root2?["unchanged"] as? [String])?.count == 2)
        #expect((root2?["updated"] as? [String: Any])?.isEmpty == true)

        let parsed2 = RemoteTokenUsageScanner.parseRemoteSyncResponse(data: out2, host: host, previousEntries: parsed1!.entries)
        #expect(parsed2?.events.count == 2)
    }

    @Test("TokenUsageAggregator filters by host and exposes sorted availableHosts and byHost totals")
    func aggregatorHostFiltering() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let now = makeDate(2026, 12, 31, 10, 0, calendar: cal)

        let events = [
            TokenUsageEvent(id: "l1", source: .codex, timestamp: makeDate(2026, 12, 31, 8, 0, calendar: cal), model: "gpt-6.3-astra", inputTokens: 100, outputTokens: 50),
            TokenUsageEvent(id: "r1", source: .antigravity, timestamp: makeDate(2026, 12, 31, 9, 0, calendar: cal), model: "gemini-4-neon", inputTokens: 400, outputTokens: 100, hostId: "remote:mini", hostName: "小主机")
        ]

        let allReport = TokenUsageAggregator.buildReport(
            events: events,
            filter: TokenUsageFilter(preset: .today, now: now, calendar: cal),
            now: now,
            calendar: cal
        )
        #expect(allReport.totals.totalTokens == 650)
        #expect(allReport.availableHosts.map(\.id) == [TokenHostIdentity.localId, "remote:mini"])
        #expect(allReport.byHost[TokenHostIdentity.localId]?.totalTokens == 150)
        #expect(allReport.byHost["remote:mini"]?.totalTokens == 500)

        var remoteOnly = TokenUsageFilter(preset: .today, now: now, calendar: cal)
        remoteOnly.selectedHosts = ["remote:mini"]
        let remoteReport = TokenUsageAggregator.buildReport(events: events, filter: remoteOnly, now: now, calendar: cal)
        #expect(remoteReport.totals.totalTokens == 500)
        #expect(remoteReport.availableHosts.count == 2)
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
