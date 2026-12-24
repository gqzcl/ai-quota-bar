import Foundation

public enum LocalTokenUsageParser {
    private static let agyEffortSuffixes = ["minimal", "low", "medium", "high", "xhigh", "max"]
    private static let agyTokenMarker = Data("\"output_tokens\"".utf8)
    private static let newlineByte: UInt8 = 0x0A

    private struct DateParsers {
        let fractional: ISO8601DateFormatter
        let plain: ISO8601DateFormatter

        init() {
            let frac = ISO8601DateFormatter()
            frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = frac

            let p = ISO8601DateFormatter()
            p.formatOptions = [.withInternetDateTime]
            self.plain = p
        }

        func parse(_ string: String?) -> Date? {
            guard let string = string, !string.isEmpty else { return nil }
            if let d = fractional.date(from: string) { return d }
            return plain.date(from: string)
        }
    }

    // MARK: - Google Antigravity

    public static func splitAntigravityModelEffort(_ raw: String) -> (model: String, effort: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ("antigravity", nil)
        }
        let lower = trimmed.lowercased()
        for suffix in agyEffortSuffixes {
            let tag = "-\(suffix)"
            if lower.hasSuffix(tag) && trimmed.count > tag.count {
                let endIdx = trimmed.index(trimmed.endIndex, offsetBy: -tag.count)
                return (String(trimmed[..<endIdx]), suffix)
            }
        }
        return (trimmed, nil)
    }

    public static func parseAntigravityTranscript(
        data: Data,
        conversationId: String,
        stepTimings: [Int: AntigravityTimingReader.StepTiming] = [:]
    ) -> [TokenUsageEvent] {
        guard !data.isEmpty else { return [] }
        let dateParsers = DateParsers()

        var eventByStep: [Int: TokenUsageEvent] = [:]
        var orderedSteps: [Int] = []

        for line in data.split(separator: newlineByte) {
            guard !line.isEmpty, line.range(of: agyTokenMarker) != nil else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            guard (obj["source"] as? String) == "MODEL" else { continue }
            guard let stepIndex = parseInt(obj["step_index"]),
                  let inputRaw = parseInt(obj["input_tokens"]),
                  let outputRaw = parseInt(obj["output_tokens"]),
                  let timestamp = dateParsers.parse(obj["created_at"] as? String) else {
                continue
            }

            let cacheRead = max(0, parseInt(obj["cache_read_tokens"]) ?? 0)
            let inputTokens = max(0, inputRaw)
            let outputTokens = max(0, outputRaw)
            guard inputTokens + cacheRead + outputTokens > 0 else { continue }

            let rawModel = (obj["model"] as? String) ?? ""
            let (model, effort) = splitAntigravityModelEffort(rawModel)
            let timing = stepTimings[stepIndex]

            let event = TokenUsageEvent(
                id: "agy:\(conversationId):\(stepIndex)",
                source: .antigravity,
                timestamp: timestamp,
                model: model,
                effort: effort,
                inputTokens: inputTokens,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: 0,
                outputTokens: outputTokens,
                reasoningTokens: 0,
                durationMs: timing?.durationMs,
                ttftMs: timing?.ttftMs
            )

            if eventByStep[stepIndex] == nil {
                orderedSteps.append(stepIndex)
            }
            eventByStep[stepIndex] = event
        }

        return orderedSteps.compactMap { eventByStep[$0] }
    }

    // MARK: - Codex CLI

    private struct RawCodexUsage: Equatable {
        let input: Int
        let cached: Int
        let cacheWrite: Int
        let output: Int
        let reasoning: Int

        var isZero: Bool {
            input == 0 && cached == 0 && cacheWrite == 0 && output == 0
        }

        func covers(_ other: RawCodexUsage) -> Bool {
            input >= other.input
                && cached >= other.cached
                && cacheWrite >= other.cacheWrite
                && output >= other.output
                && reasoning >= other.reasoning
        }

        func minus(_ other: RawCodexUsage) -> RawCodexUsage {
            RawCodexUsage(
                input: max(0, input - other.input),
                cached: max(0, cached - other.cached),
                cacheWrite: max(0, cacheWrite - other.cacheWrite),
                output: max(0, output - other.output),
                reasoning: max(0, reasoning - other.reasoning)
            )
        }

        func toEvent(
            id: String,
            timestamp: Date,
            model: String,
            durationMs: Int? = nil,
            ttftMs: Int? = nil
        ) -> TokenUsageEvent {
            let cacheRead = max(0, cached)
            let cacheWriteClamped = max(0, cacheWrite)
            // Codex's input_tokens includes cached_input_tokens and cache_write_input_tokens
            let nonCachedInput = max(0, input - cacheRead - cacheWriteClamped)
            return TokenUsageEvent(
                id: id,
                source: .codex,
                timestamp: timestamp,
                model: model.isEmpty ? "codex" : model,
                effort: nil,
                inputTokens: nonCachedInput,
                cacheReadTokens: cacheRead,
                cacheWriteTokens: cacheWriteClamped,
                outputTokens: max(0, output),
                reasoningTokens: max(0, reasoning),
                durationMs: durationMs,
                ttftMs: ttftMs
            )
        }
    }

    private static let codexAnswerPayloadTypes: Set<String> = [
        "reasoning",
        "magpie_reasoning",
        "function_call",
        "custom_tool_call",
        "web_search_call",
        "local_shell_call",
        "tool_search_call",
        "image_generation_call"
    ]

    public static func parseCodexRollout(data: Data, fallbackSessionId: String) -> [TokenUsageEvent] {
        guard !data.isEmpty else { return [] }
        let dateParsers = DateParsers()
        let maxReasonableDurationMs = 7_200_000 // 2 hours

        var events: [TokenUsageEvent] = []
        var sessionId = fallbackSessionId
        var currentModel = "codex"
        var currentTurnId = ""
        var seenResponseIds = Set<String>()
        var lastRecordUsage: RawCodexUsage?
        var lastRecordThreadTotal: RawCodexUsage?
        var prevTotal: RawCodexUsage?
        var fallbackCounter = 0

        // Two-tier timing anchors (adapted from yetone/magpie internal/sessions/calls.go)
        var lastIn: Date?
        var answering = false
        var askedAt: Date?
        var askedTurn = ""
        var answered: Date?
        var lastCallTime: Date?
        var turnEventIndices: [String: [Int]] = [:]
        var turnCompleteTiming: [String: (durationMs: Int, ttftMs: Int?)] = [:]

        func appendEvent(usage: RawCodexUsage, id: String, timestamp: Date, model: String, turnId: String) {
            var asked = lastIn
            var end = timestamp
            if answering && askedTurn == turnId {
                if let savedAsked = askedAt {
                    asked = savedAsked
                }
                // Tool output arrived before the usage record; end at the model's answer item so tool runtime is excluded
                if let li = lastIn, let ans = answered, li > ans, ans <= timestamp {
                    end = ans
                }
            }
            if let a = asked, a > timestamp {
                asked = nil
            }
            if let prevCall = lastCallTime {
                if let a = asked {
                    if prevCall > a { asked = prevCall }
                } else {
                    asked = prevCall
                }
            }
            answering = false

            var durationMs: Int?
            if let a = asked, end > a {
                let diffMs = Int((end.timeIntervalSince(a) * 1000.0).rounded())
                if (1...maxReasonableDurationMs).contains(diffMs) {
                    durationMs = diffMs
                }
            }

            let idx = events.count
            events.append(usage.toEvent(
                id: id,
                timestamp: timestamp,
                model: model,
                durationMs: durationMs,
                ttftMs: nil
            ))

            if let prevCall = lastCallTime {
                if timestamp > prevCall { lastCallTime = timestamp }
            } else {
                lastCallTime = timestamp
            }

            if !turnId.isEmpty {
                turnEventIndices[turnId, default: []].append(idx)
                if turnEventIndices[turnId]?.count == 1, let exact = turnCompleteTiming[turnId] {
                    events[idx].durationMs = exact.durationMs
                    events[idx].ttftMs = exact.ttftMs
                }
            }
        }

        for line in data.split(separator: newlineByte) {
            guard !line.isEmpty else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let topType = obj["type"] as? String else {
                continue
            }

            let payload = obj["payload"] as? [String: Any]
            let payloadType = payload?["type"] as? String
            let lineTimestamp = dateParsers.parse(obj["timestamp"] as? String)

            // Track model answer items (start/end of model response window)
            if topType == "response_item", let pt = payloadType {
                let isAnswerItem = codexAnswerPayloadTypes.contains(pt)
                    || (pt == "message" && (payload?["role"] as? String) == "assistant")
                if isAnswerItem {
                    if !answering {
                        answering = true
                        askedAt = lastIn
                        askedTurn = currentTurnId
                    }
                    if let ts = lineTimestamp {
                        answered = ts
                    }
                    continue
                }

                let isInputItem = pt == "function_call_output"
                    || pt == "custom_tool_call_output"
                    || (pt == "message" && (payload?["role"] as? String) == "user")
                if isInputItem {
                    if let ts = lineTimestamp {
                        lastIn = ts
                    }
                    continue
                }
            }

            if topType == "event_msg", payloadType == "user_message" {
                if let ts = lineTimestamp {
                    lastIn = ts
                }
                continue
            }

            // Track session id
            if topType == "session_meta", let id = nonEmptyString(payload?["id"]) {
                sessionId = id
                continue
            }

            // Track active model & turn id
            if topType == "turn_context" {
                if let model = nonEmptyString(payload?["model"]) {
                    currentModel = model
                }
                if let tid = nonEmptyString(payload?["turn_id"]) {
                    currentTurnId = tid
                }
                continue
            }

            if topType == "event_msg", payloadType == "task_started" {
                if let tid = nonEmptyString(payload?["turn_id"]) {
                    currentTurnId = tid
                }
                if let ts = lineTimestamp {
                    lastIn = ts
                }
                answering = false
                continue
            }

            if topType == "event_msg", payloadType == "task_complete", let payload = payload {
                let tid = nonEmptyString(payload["turn_id"]) ?? currentTurnId
                if !tid.isEmpty,
                   let dur = parseInt(payload["duration_ms"]),
                   (1...maxReasonableDurationMs).contains(dur) {
                    let ttftRaw = parseInt(payload["time_to_first_token_ms"])
                    let ttft = ttftRaw.flatMap { $0 >= 0 ? $0 : nil }
                    turnCompleteTiming[tid] = (durationMs: dur, ttftMs: ttft)
                    if let indices = turnEventIndices[tid], indices.count == 1 {
                        events[indices[0]].durationMs = dur
                        events[indices[0]].ttftMs = ttft
                    }
                }
                continue
            }

            if topType == "event_msg", payloadType == "thread_settings_applied" {
                if let settings = payload?["thread_settings"] as? [String: Any],
                   let model = nonEmptyString(settings["model"]) {
                    currentModel = model
                }
                continue
            }

            // 1. Newer Codex emits top-level token_usage_record (~1s before token_count)
            if topType == "token_usage_record", let payload = payload {
                if let model = nonEmptyString(payload["model"]) {
                    currentModel = model
                }
                let turnId = nonEmptyString(payload["turn_id"]) ?? currentTurnId
                if !turnId.isEmpty { currentTurnId = turnId }
                guard let timestamp = lineTimestamp,
                      let usage = parseCodexUsage(payload["usage"]) else {
                    continue
                }
                let recordSession = nonEmptyString(payload["session_id"]) ?? sessionId
                let responseId = nonEmptyString(payload["response_id"])
                let threadTotal = parseCodexUsage(payload["thread_token_usage"])

                if let responseId = responseId {
                    let dedupKey = "\(recordSession)\0\(responseId)"
                    if seenResponseIds.contains(dedupKey) {
                        lastRecordUsage = usage
                        if let tt = threadTotal { lastRecordThreadTotal = tt }
                        continue
                    }
                    seenResponseIds.insert(dedupKey)
                }

                lastRecordUsage = usage
                if let tt = threadTotal { lastRecordThreadTotal = tt }

                guard !usage.isZero else { continue }
                let eventId: String
                if let responseId = responseId {
                    eventId = "codex:\(recordSession):\(responseId)"
                } else {
                    fallbackCounter += 1
                    eventId = "codex:\(recordSession):rec:\(fallbackCounter)"
                }
                appendEvent(usage: usage, id: eventId, timestamp: timestamp, model: currentModel, turnId: turnId)
                continue
            }

            // 2. Explicit compaction record
            if (topType == "compacted" || payloadType == "compacted"), let payload = payload {
                answering = false
                if let compactionId = nonEmptyString(payload["compaction_response_id"]),
                   let latest = payload["latest_token_usage_record"] as? [String: Any],
                   let usage = parseCodexUsage(latest["usage"]),
                   !usage.isZero {
                    let recordSession = nonEmptyString(latest["session_id"]) ?? sessionId
                    let dedupKey = "\(recordSession)\0\(compactionId)"
                    if !seenResponseIds.contains(dedupKey) {
                        seenResponseIds.insert(dedupKey)
                        if let timestamp = lineTimestamp {
                            let model = nonEmptyString(latest["model"]) ?? currentModel
                            let turnId = nonEmptyString(latest["turn_id"]) ?? currentTurnId
                            appendEvent(
                                usage: usage,
                                id: "codex:\(recordSession):\(compactionId)",
                                timestamp: timestamp,
                                model: model,
                                turnId: turnId
                            )
                        }
                    }
                }
                continue
            }

            // 3. event_msg / token_count (paired echo or legacy rollout)
            if topType == "event_msg", payloadType == "token_count", let payload = payload {
                guard let info = payload["info"] as? [String: Any] else { continue }
                let total = parseCodexUsage(info["total_token_usage"])
                let last = parseCodexUsage(info["last_token_usage"])

                // Skip duplicate echo already counted by the immediately preceding token_usage_record
                let matchesLastRecord = (last != nil && lastRecordUsage != nil && last == lastRecordUsage)
                let matchesThreadTotal = (total != nil && lastRecordThreadTotal != nil && total == lastRecordThreadTotal)
                if matchesLastRecord || matchesThreadTotal {
                    if let t = total { prevTotal = t }
                    lastRecordUsage = nil
                    lastRecordThreadTotal = nil
                    continue
                }

                // Clear stale record marker once we see an unrelated token_count
                lastRecordUsage = nil
                lastRecordThreadTotal = nil

                // Skip duplicate total snapshot
                if let total = total, let prev = prevTotal, total == prev {
                    continue
                }

                let resolvedUsage: RawCodexUsage?
                if let last = last {
                    // Explicit zero last_token_usage (e.g. fork replay checkpoint) must be skipped
                    resolvedUsage = last.isZero ? nil : last
                } else if let total = total {
                    if let prev = prevTotal, total.covers(prev) {
                        let delta = total.minus(prev)
                        resolvedUsage = delta.isZero ? nil : delta
                    } else {
                        resolvedUsage = total.isZero ? nil : total
                    }
                } else {
                    resolvedUsage = nil
                }

                if let total = total {
                    prevTotal = total
                }

                guard let usage = resolvedUsage,
                      let timestamp = lineTimestamp else {
                    continue
                }

                fallbackCounter += 1
                appendEvent(
                    usage: usage,
                    id: "codex:\(sessionId):tc:\(fallbackCounter)",
                    timestamp: timestamp,
                    model: currentModel,
                    turnId: currentTurnId
                )
            }
        }

        return events
    }

    // MARK: - Helpers

    private static func parseCodexUsage(_ value: Any?) -> RawCodexUsage? {
        guard let dict = value as? [String: Any],
              let input = parseInt(dict["input_tokens"]),
              let output = parseInt(dict["output_tokens"]) else {
            return nil
        }
        return RawCodexUsage(
            input: max(0, input),
            cached: max(0, parseInt(dict["cached_input_tokens"]) ?? 0),
            cacheWrite: max(0, parseInt(dict["cache_write_input_tokens"]) ?? 0),
            output: max(0, output),
            reasoning: max(0, parseInt(dict["reasoning_output_tokens"]) ?? 0)
        )
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
