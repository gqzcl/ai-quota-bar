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

        func toEvent(id: String, timestamp: Date, model: String) -> TokenUsageEvent {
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
                reasoningTokens: max(0, reasoning)
            )
        }
    }

    public static func parseCodexRollout(data: Data, fallbackSessionId: String) -> [TokenUsageEvent] {
        guard !data.isEmpty else { return [] }
        let dateParsers = DateParsers()

        var events: [TokenUsageEvent] = []
        var sessionId = fallbackSessionId
        var currentModel = "codex"
        var seenResponseIds = Set<String>()
        var lastRecordUsage: RawCodexUsage?
        var lastRecordThreadTotal: RawCodexUsage?
        var prevTotal: RawCodexUsage?
        var fallbackCounter = 0

        for line in data.split(separator: newlineByte) {
            guard !line.isEmpty else { continue }
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let topType = obj["type"] as? String else {
                continue
            }

            let payload = obj["payload"] as? [String: Any]
            let payloadType = payload?["type"] as? String

            // Track session id
            if topType == "session_meta", let id = nonEmptyString(payload?["id"]) {
                sessionId = id
                continue
            }

            // Track active model
            if topType == "turn_context" {
                if let model = nonEmptyString(payload?["model"]) {
                    currentModel = model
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
                guard let timestamp = dateParsers.parse(obj["timestamp"] as? String),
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
                events.append(usage.toEvent(id: eventId, timestamp: timestamp, model: currentModel))
                continue
            }

            // 2. Explicit compaction record
            if (topType == "compacted" || payloadType == "compacted"), let payload = payload {
                if let compactionId = nonEmptyString(payload["compaction_response_id"]),
                   let latest = payload["latest_token_usage_record"] as? [String: Any],
                   let usage = parseCodexUsage(latest["usage"]),
                   !usage.isZero {
                    let recordSession = nonEmptyString(latest["session_id"]) ?? sessionId
                    let dedupKey = "\(recordSession)\0\(compactionId)"
                    if !seenResponseIds.contains(dedupKey) {
                        seenResponseIds.insert(dedupKey)
                        if let timestamp = dateParsers.parse(obj["timestamp"] as? String) {
                            let model = nonEmptyString(latest["model"]) ?? currentModel
                            events.append(usage.toEvent(
                                id: "codex:\(recordSession):\(compactionId)",
                                timestamp: timestamp,
                                model: model
                            ))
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
                      let timestamp = dateParsers.parse(obj["timestamp"] as? String) else {
                    continue
                }

                fallbackCounter += 1
                events.append(usage.toEvent(
                    id: "codex:\(sessionId):tc:\(fallbackCounter)",
                    timestamp: timestamp,
                    model: currentModel
                ))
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
