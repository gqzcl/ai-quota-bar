import Foundation

public struct CachedRemoteFileEntry: Codable, Equatable, Sendable {
    public var fileSize: Int64
    public var modifiedAtEpoch: TimeInterval
    public var source: TokenSource
    public var events: [TokenUsageEvent]

    public init(fileSize: Int64, modifiedAtEpoch: TimeInterval, source: TokenSource, events: [TokenUsageEvent]) {
        self.fileSize = fileSize
        self.modifiedAtEpoch = modifiedAtEpoch
        self.source = source
        self.events = events
    }
}

private struct CachedRemoteHost: Codable {
    var lastSyncedAt: Date?
    var entries: [String: CachedRemoteFileEntry]
}

private struct RemoteTokenDiskCache: Codable {
    var version: Int
    var hosts: [String: CachedRemoteHost]

    static let currentVersion = 1

    static func empty() -> RemoteTokenDiskCache {
        RemoteTokenDiskCache(version: currentVersion, hosts: [:])
    }
}

public enum RemoteTokenUsageScanner {
    private static let sshExecutable = "/usr/bin/ssh"
    private static let syncTimeoutSeconds: TimeInterval = 25
    private static let testTimeoutSeconds: TimeInterval = 8

    // MARK: - Cache Helpers

    public static func loadCachedEvents(
        for hosts: [RemoteHostConfig],
        cacheURL: URL
    ) -> (events: [TokenUsageEvent], statuses: [UUID: RemoteHostSyncStatus]) {
        let cache = loadCache(from: cacheURL)
        var allEvents: [TokenUsageEvent] = []
        var statuses: [UUID: RemoteHostSyncStatus] = [:]

        for host in hosts {
            guard host.isEnabled else { continue }
            guard let cachedHost = cache.hosts[host.hostKey] else {
                statuses[host.id] = RemoteHostSyncStatus(
                    hostId: host.id,
                    isOnline: false,
                    lastSyncedAt: nil,
                    codexFileCount: 0,
                    antigravityFileCount: 0,
                    eventCount: 0,
                    errorMessage: "尚未同步"
                )
                continue
            }

            let stats = collectStats(from: cachedHost.entries, host: host)
            allEvents.append(contentsOf: stats.events)
            statuses[host.id] = RemoteHostSyncStatus(
                hostId: host.id,
                isOnline: false,
                lastSyncedAt: cachedHost.lastSyncedAt,
                codexFileCount: stats.codexFiles,
                antigravityFileCount: stats.agyFiles,
                eventCount: stats.events.count,
                errorMessage: nil
            )
        }

        return (allEvents, statuses)
    }

    public static func removeCachedHost(hostId: UUID, cacheURL: URL) {
        var cache = loadCache(from: cacheURL)
        let key = "remote:\(hostId.uuidString)"
        guard cache.hosts.removeValue(forKey: key) != nil else { return }
        saveCache(cache, to: cacheURL)
    }

    // MARK: - Sync & Test

    public static func syncAll(
        hosts: [RemoteHostConfig],
        cacheURL: URL,
        now: Date = Date()
    ) async -> (events: [TokenUsageEvent], statuses: [UUID: RemoteHostSyncStatus]) {
        let enabledHosts = hosts.filter(\.isEnabled)
        guard !enabledHosts.isEmpty else {
            return ([], [:])
        }

        var cache = loadCache(from: cacheURL)
        // Drop stale cache entries for deleted hosts
        let validKeys = Set(hosts.map(\.hostKey))
        var cacheChanged = false
        for existingKey in Array(cache.hosts.keys) where !validKeys.contains(existingKey) {
            cache.hosts.removeValue(forKey: existingKey)
            cacheChanged = true
        }

        struct HostSyncOutcome: Sendable {
            let host: RemoteHostConfig
            let updatedHostCache: CachedRemoteHost?
            let status: RemoteHostSyncStatus
            let events: [TokenUsageEvent]
        }

        let initialCacheSnapshot = cache
        let outcomes = await withTaskGroup(of: HostSyncOutcome.self, returning: [HostSyncOutcome].self) { group in
            for host in enabledHosts {
                let previous = initialCacheSnapshot.hosts[host.hostKey]
                group.addTask {
                    let prevEntries = previous?.entries ?? [:]
                    let manifestJSON = buildManifestJSON(from: prevEntries)
                    let script = buildRemoteExtractorScript(manifestJSON: manifestJSON)
                    let result = await runSSH(
                        target: host.sshTarget,
                        port: host.port,
                        remoteCommand: "python3 -",
                        stdinData: Data(script.utf8),
                        timeoutSeconds: syncTimeoutSeconds
                    )

                    guard result.exitCode == 0,
                          let stdoutData = result.stdout.data(using: .utf8),
                          let parsed = parseRemoteSyncResponse(
                              data: stdoutData,
                              host: host,
                              previousEntries: prevEntries,
                              now: now
                          ) else {
                        let fallback = collectStats(from: prevEntries, host: host)
                        let errMsg = formatSSHError(result: result)
                        return HostSyncOutcome(
                            host: host,
                            updatedHostCache: nil,
                            status: RemoteHostSyncStatus(
                                hostId: host.id,
                                isOnline: false,
                                lastSyncedAt: previous?.lastSyncedAt,
                                codexFileCount: fallback.codexFiles,
                                antigravityFileCount: fallback.agyFiles,
                                eventCount: fallback.events.count,
                                errorMessage: errMsg
                            ),
                            events: fallback.events
                        )
                    }

                    let updated = CachedRemoteHost(lastSyncedAt: now, entries: parsed.entries)
                    return HostSyncOutcome(
                        host: host,
                        updatedHostCache: updated,
                        status: RemoteHostSyncStatus(
                            hostId: host.id,
                            isOnline: true,
                            lastSyncedAt: now,
                            codexFileCount: parsed.codexFiles,
                            antigravityFileCount: parsed.agyFiles,
                            eventCount: parsed.events.count,
                            errorMessage: nil
                        ),
                        events: parsed.events
                    )
                }
            }

            var collected: [HostSyncOutcome] = []
            for await outcome in group {
                collected.append(outcome)
            }
            return collected
        }

        var allEvents: [TokenUsageEvent] = []
        var statuses: [UUID: RemoteHostSyncStatus] = [:]
        for outcome in outcomes {
            if let updated = outcome.updatedHostCache {
                cache.hosts[outcome.host.hostKey] = updated
                cacheChanged = true
            }
            statuses[outcome.host.id] = outcome.status
            allEvents.append(contentsOf: outcome.events)
        }

        if cacheChanged {
            saveCache(cache, to: cacheURL)
        }

        return (allEvents, statuses)
    }

    public static func testConnection(host: RemoteHostConfig) async -> (ok: Bool, message: String) {
        let target = host.sshTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            return (false, "请填写 SSH 地址（如 user@192.168.1.10）")
        }

        let probeScript = """
        import glob, json, os, platform, sys
        home = os.path.expanduser("~")
        codex = len(glob.glob(os.path.join(home, ".codex/sessions/**/*.jsonl"), recursive=True))
        agy = 0
        for rel in (".gemini/antigravity", ".gemini/antigravity-insiders", ".gemini/antigravity-cli"):
            agy += len(glob.glob(os.path.join(home, rel, "brain/*/.system_generated/logs/transcript_full.jsonl")))
        print(json.dumps({
            "system": platform.system(),
            "node": platform.node(),
            "python": platform.python_version(),
            "codex": codex,
            "agy": agy
        }))
        """

        let result = await runSSH(
            target: target,
            port: host.port,
            remoteCommand: "python3 -",
            stdinData: Data(probeScript.utf8),
            timeoutSeconds: testTimeoutSeconds
        )

        guard result.exitCode == 0,
              let data = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return (false, formatSSHError(result: result))
        }

        let node = (obj["node"] as? String) ?? target
        let system = (obj["system"] as? String) ?? "Unknown"
        let pyVer = (obj["python"] as? String) ?? "?"
        let codex = parseInt(obj["codex"]) ?? 0
        let agy = parseInt(obj["agy"]) ?? 0
        return (true, "连接成功：\(node) (\(system), Python \(pyVer)) · 发现 Codex \(codex) 个 / AGY \(agy) 个日志")
    }

    // MARK: - Response Parser (Pure & Testable)

    public static func parseRemoteSyncResponse(
        data: Data,
        host: RemoteHostConfig,
        previousEntries: [String: CachedRemoteFileEntry],
        now: Date = Date()
    ) -> (entries: [String: CachedRemoteFileEntry], events: [TokenUsageEvent], codexFiles: Int, agyFiles: Int)? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (root["version"] as? Int) == 1 else {
            return nil
        }

        let unchangedPaths = (root["unchanged"] as? [String]) ?? []
        let updatedDict = (root["updated"] as? [String: [String: Any]]) ?? [:]

        var newEntries: [String: CachedRemoteFileEntry] = [:]

        for path in unchangedPaths {
            if let existing = previousEntries[path] {
                newEntries[path] = existing
            }
        }

        let fracFormatter = ISO8601DateFormatter()
        fracFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plainFormatter = ISO8601DateFormatter()
        plainFormatter.formatOptions = [.withInternetDateTime]

        func parseISODate(_ raw: String?) -> Date? {
            guard let raw = raw, !raw.isEmpty else { return nil }
            return fracFormatter.date(from: raw) ?? plainFormatter.date(from: raw)
        }

        for (path, info) in updatedDict {
            let fileSize = (info["size"] as? NSNumber)?.int64Value ?? Int64(parseInt(info["size"]) ?? 0)
            let mtime = (info["mtime"] as? NSNumber)?.doubleValue ?? 0
            let sourceRaw = (info["source"] as? String) ?? ""
            guard let source = TokenSource(rawValue: sourceRaw) else { continue }
            let rawEvents = (info["events"] as? [[Any]]) ?? []

            var parsedEvents: [TokenUsageEvent] = []
            parsedEvents.reserveCapacity(rawEvents.count)
            for row in rawEvents {
                guard row.count >= 12,
                      let rawId = row[0] as? String,
                      let rowSourceRaw = row[1] as? String,
                      let rowSource = TokenSource(rawValue: rowSourceRaw),
                      let tsStr = row[2] as? String,
                      let ts = parseISODate(tsStr),
                      let model = row[3] as? String,
                      let inputTokens = parseInt(row[5]),
                      let cacheReadTokens = parseInt(row[6]),
                      let cacheWriteTokens = parseInt(row[7]),
                      let outputTokens = parseInt(row[8]),
                      let reasoningTokens = parseInt(row[9]) else {
                    continue
                }
                let effort = row[4] as? String
                let durationMs = parseInt(row[10])
                let ttftMs = parseInt(row[11])

                parsedEvents.append(TokenUsageEvent(
                    id: "\(host.hostKey):\(rawId)",
                    source: rowSource,
                    timestamp: ts,
                    model: model,
                    effort: effort,
                    inputTokens: inputTokens,
                    cacheReadTokens: cacheReadTokens,
                    cacheWriteTokens: cacheWriteTokens,
                    outputTokens: outputTokens,
                    reasoningTokens: reasoningTokens,
                    durationMs: durationMs,
                    ttftMs: ttftMs,
                    hostId: host.hostKey,
                    hostName: host.name
                ))
            }

            newEntries[path] = CachedRemoteFileEntry(
                fileSize: fileSize,
                modifiedAtEpoch: mtime,
                source: source,
                events: parsedEvents
            )
        }

        let stats = collectStats(from: newEntries, host: host)
        return (newEntries, stats.events, stats.codexFiles, stats.agyFiles)
    }

    // MARK: - Embedded Read-Only Python 3 Extractor

    public static func buildRemoteExtractorScript(
        manifestJSON: String,
        homeDirectoryOverride: String? = nil
    ) -> String {
        let manifestB64 = Data(manifestJSON.utf8).base64EncodedString()
        let homeB64 = homeDirectoryOverride.map { Data($0.utf8).base64EncodedString() } ?? ""

        return """
import base64
import datetime
import glob
import json
import os
import sqlite3

MANIFEST = json.loads(base64.b64decode("\(manifestB64)").decode("utf-8"))
HOME_OVERRIDE_B64 = "\(homeB64)"
HOME = base64.b64decode(HOME_OVERRIDE_B64).decode("utf-8") if HOME_OVERRIDE_B64 else os.path.expanduser("~")

AGY_EFFORTS = ("minimal", "low", "medium", "high", "xhigh", "max")
CODEX_ANSWER_TYPES = {
    "reasoning", "magpie_reasoning", "function_call", "custom_tool_call",
    "web_search_call", "local_shell_call", "tool_search_call", "image_generation_call"
}
MAX_CODEX_DUR_MS = 7_200_000
MAX_AGY_DUR_MS = 600_000


def parse_iso(s):
    if not s or not isinstance(s, str):
        return None
    try:
        dt = datetime.datetime.fromisoformat(s.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=datetime.timezone.utc)
        return dt
    except Exception:
        return None


def parse_int(v):
    if isinstance(v, bool) or v is None:
        return None
    if isinstance(v, int):
        return v
    if isinstance(v, float):
        return int(v)
    if isinstance(v, str):
        try:
            return int(v.strip())
        except Exception:
            return None
    return None


def non_empty_str(v):
    if isinstance(v, str):
        t = v.strip()
        return t if t else None
    return None


def split_agy_model(raw):
    t = (raw or "").strip()
    if not t:
        return ("antigravity", None)
    low = t.lower()
    for suf in AGY_EFFORTS:
        tag = "-" + suf
        if low.endswith(tag) and len(t) > len(tag):
            return (t[:-len(tag)], suf)
    return (t, None)


def pb_walk(buf):
    i, n = 0, len(buf)
    while i < n:
        tag = 0
        shift = 0
        ok = False
        while i < n:
            b = buf[i]
            i += 1
            tag |= (b & 0x7F) << shift
            if (b & 0x80) == 0:
                ok = True
                break
            shift += 7
            if shift >= 64:
                return
        if not ok:
            return
        fnum, wtype = tag >> 3, tag & 7
        if fnum <= 0:
            return
        if wtype == 0:
            val = 0
            shift = 0
            ok = False
            while i < n:
                b = buf[i]
                i += 1
                val |= (b & 0x7F) << shift
                if (b & 0x80) == 0:
                    ok = True
                    break
                shift += 7
                if shift >= 64:
                    return
            if not ok:
                return
            yield fnum, val, None
        elif wtype == 1:
            if i + 8 > n:
                return
            i += 8
        elif wtype == 2:
            ln = 0
            shift = 0
            ok = False
            while i < n:
                b = buf[i]
                i += 1
                ln |= (b & 0x7F) << shift
                if (b & 0x80) == 0:
                    ok = True
                    break
                shift += 7
                if shift >= 64:
                    return
            if not ok or i + ln > n:
                return
            yield fnum, 0, buf[i:i + ln]
            i += ln
        elif wtype == 5:
            if i + 4 > n:
                return
            i += 4
        else:
            return


def pb_ts(buf):
    sec = 0
    nanos = 0
    for fnum, val, data in pb_walk(buf):
        if data is None:
            if fnum == 1:
                sec = val
            elif fnum == 2:
                nanos = val
    if sec > 1_000_000_000:
        return sec + nanos / 1e9
    return None


def read_agy_timings(db_path):
    if not db_path or not os.path.exists(db_path):
        return {}
    has_wal = os.path.exists(db_path + "-wal")
    uris = [f"file:{db_path}?mode=ro", f"file:{db_path}?mode=ro&immutable=1"] if has_wal else [f"file:{db_path}?mode=ro&immutable=1"]
    for uri in uris:
        conn = None
        try:
            conn = sqlite3.connect(uri, uri=True, timeout=0.5)
            out = {}
            for idx, blob in conn.execute("SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL"):
                if not blob:
                    continue
                t1 = t6 = t7 = None
                for fnum, _, data in pb_walk(blob):
                    if data is None:
                        continue
                    if fnum == 1:
                        t1 = pb_ts(data)
                    elif fnum == 6:
                        t6 = pb_ts(data)
                    elif fnum == 7:
                        t7 = pb_ts(data)
                if t1 is not None and t7 is not None and t7 > t1:
                    dur_ms = int(round((t7 - t1) * 1000.0))
                    if 1 <= dur_ms <= MAX_AGY_DUR_MS:
                        ttft_ms = None
                        if t6 is not None and t1 <= t6 <= t7:
                            ttft_ms = int(round((t6 - t1) * 1000.0))
                        out[int(idx)] = (dur_ms, ttft_ms)
            return out
        except Exception:
            continue
        finally:
            if conn is not None:
                try:
                    conn.close()
                except Exception:
                    pass
    return {}


def parse_agy_transcript(path, conv_id, db_path):
    timings = read_agy_timings(db_path)
    by_step = {}
    order = []
    with open(path, "rb") as f:
        for raw in f:
            if b'"output_tokens"' not in raw:
                continue
            try:
                obj = json.loads(raw)
            except Exception:
                continue
            if obj.get("source") != "MODEL":
                continue
            step = parse_int(obj.get("step_index"))
            inp = parse_int(obj.get("input_tokens"))
            out = parse_int(obj.get("output_tokens"))
            ts_str = obj.get("created_at")
            ts_dt = parse_iso(ts_str)
            if step is None or inp is None or out is None or ts_dt is None:
                continue
            cr = max(0, parse_int(obj.get("cache_read_tokens")) or 0)
            inp = max(0, inp)
            out = max(0, out)
            if inp + cr + out <= 0:
                continue
            model, effort = split_agy_model(obj.get("model") or "")
            dur_ms, ttft_ms = timings.get(step, (None, None))
            ev = [
                f"agy:{conv_id}:{step}",
                "antigravity",
                ts_dt.astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
                model,
                effort,
                inp,
                cr,
                0,
                out,
                0,
                dur_ms,
                ttft_ms,
            ]
            if step not in by_step:
                order.append(step)
            by_step[step] = ev
    return [by_step[s] for s in order]


def parse_codex_usage(val):
    if not isinstance(val, dict):
        return None
    inp = parse_int(val.get("input_tokens"))
    out = parse_int(val.get("output_tokens"))
    if inp is None or out is None:
        return None
    return (
        max(0, inp),
        max(0, parse_int(val.get("cached_input_tokens")) or 0),
        max(0, parse_int(val.get("cache_write_input_tokens")) or 0),
        max(0, out),
        max(0, parse_int(val.get("reasoning_output_tokens")) or 0),
    )


def usage_zero(u):
    return u[0] == 0 and u[1] == 0 and u[2] == 0 and u[3] == 0


def usage_covers(a, b):
    return all(a[i] >= b[i] for i in range(5))


def usage_minus(a, b):
    return tuple(max(0, a[i] - b[i]) for i in range(5))


def parse_codex_rollout(path, fallback_sid):
    events = []
    session_id = fallback_sid
    current_model = "codex"
    current_turn = ""
    seen_resp = set()
    last_rec_usage = None
    last_rec_tt = None
    prev_total = None
    fallback_counter = 0

    last_in = None
    answering = False
    asked_at = None
    asked_turn = ""
    answered = None
    last_call_time = None
    turn_event_indices = {}
    turn_complete_timing = {}

    def append_event(usage, eid, ts_dt, model, turn_id):
        nonlocal answering, last_call_time
        asked = last_in
        end = ts_dt
        if answering and asked_turn == turn_id:
            if asked_at is not None:
                asked = asked_at
            if last_in is not None and answered is not None and last_in > answered and answered <= ts_dt:
                end = answered
        if asked is not None and asked > ts_dt:
            asked = None
        if last_call_time is not None:
            if asked is None or last_call_time > asked:
                asked = last_call_time
        answering = False

        dur_ms = None
        if asked is not None and end > asked:
            diff = int(round((end - asked).total_seconds() * 1000.0))
            if 1 <= diff <= MAX_CODEX_DUR_MS:
                dur_ms = diff

        cache_read = usage[1]
        cache_write = usage[2]
        non_cached = max(0, usage[0] - cache_read - cache_write)
        idx = len(events)
        events.append([
            eid,
            "codex",
            ts_dt.astimezone(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
            model if model else "codex",
            None,
            non_cached,
            cache_read,
            cache_write,
            usage[3],
            usage[4],
            dur_ms,
            None,
        ])

        if last_call_time is None or ts_dt > last_call_time:
            last_call_time = ts_dt

        if turn_id:
            lst = turn_event_indices.setdefault(turn_id, [])
            lst.append(idx)
            if len(lst) == 1 and turn_id in turn_complete_timing:
                d_exact, ttft_exact = turn_complete_timing[turn_id]
                events[idx][10] = d_exact
                events[idx][11] = ttft_exact

    with open(path, "rb") as f:
        for raw in f:
            raw = raw.strip()
            if not raw:
                continue
            try:
                obj = json.loads(raw)
            except Exception:
                continue
            top_type = obj.get("type")
            if not isinstance(top_type, str):
                continue
            payload = obj.get("payload")
            if not isinstance(payload, dict):
                payload = None
            pt = payload.get("type") if payload else None
            ts_dt = parse_iso(obj.get("timestamp"))

            if top_type == "response_item" and isinstance(pt, str):
                if pt in CODEX_ANSWER_TYPES or (pt == "message" and payload.get("role") == "assistant"):
                    if not answering:
                        answering = True
                        asked_at = last_in
                        asked_turn = current_turn
                    if ts_dt is not None:
                        answered = ts_dt
                    continue
                if pt in ("function_call_output", "custom_tool_call_output") or (pt == "message" and payload.get("role") == "user"):
                    if ts_dt is not None:
                        last_in = ts_dt
                    continue

            if top_type == "event_msg" and pt == "user_message":
                if ts_dt is not None:
                    last_in = ts_dt
                continue

            if top_type == "session_meta" and payload:
                sid = non_empty_str(payload.get("id"))
                if sid:
                    session_id = sid
                continue

            if top_type == "turn_context" and payload:
                m = non_empty_str(payload.get("model"))
                if m:
                    current_model = m
                tid = non_empty_str(payload.get("turn_id"))
                if tid:
                    current_turn = tid
                continue

            if top_type == "event_msg" and pt == "task_started" and payload:
                tid = non_empty_str(payload.get("turn_id"))
                if tid:
                    current_turn = tid
                if ts_dt is not None:
                    last_in = ts_dt
                answering = False
                continue

            if top_type == "event_msg" and pt == "task_complete" and payload:
                tid = non_empty_str(payload.get("turn_id")) or current_turn
                dur = parse_int(payload.get("duration_ms"))
                if tid and dur is not None and 1 <= dur <= MAX_CODEX_DUR_MS:
                    ttft_raw = parse_int(payload.get("time_to_first_token_ms"))
                    ttft = ttft_raw if (ttft_raw is not None and ttft_raw >= 0) else None
                    turn_complete_timing[tid] = (dur, ttft)
                    lst = turn_event_indices.get(tid)
                    if lst and len(lst) == 1:
                        events[lst[0]][10] = dur
                        events[lst[0]][11] = ttft
                continue

            if top_type == "event_msg" and pt == "thread_settings_applied" and payload:
                settings = payload.get("thread_settings")
                if isinstance(settings, dict):
                    m = non_empty_str(settings.get("model"))
                    if m:
                        current_model = m
                continue

            if top_type == "token_usage_record" and payload:
                m = non_empty_str(payload.get("model"))
                if m:
                    current_model = m
                tid = non_empty_str(payload.get("turn_id")) or current_turn
                if tid:
                    current_turn = tid
                usage = parse_codex_usage(payload.get("usage"))
                if ts_dt is None or usage is None:
                    continue
                rec_sid = non_empty_str(payload.get("session_id")) or session_id
                rid = non_empty_str(payload.get("response_id"))
                tt = parse_codex_usage(payload.get("thread_token_usage"))
                if rid:
                    key = f"{rec_sid}\\x00{rid}"
                    if key in seen_resp:
                        last_rec_usage = usage
                        if tt is not None:
                            last_rec_tt = tt
                        continue
                    seen_resp.add(key)
                last_rec_usage = usage
                if tt is not None:
                    last_rec_tt = tt
                if usage_zero(usage):
                    continue
                if rid:
                    eid = f"codex:{rec_sid}:{rid}"
                else:
                    fallback_counter += 1
                    eid = f"codex:{rec_sid}:rec:{fallback_counter}"
                append_event(usage, eid, ts_dt, current_model, tid)
                continue

            if (top_type == "compacted" or pt == "compacted") and payload:
                answering = False
                cid = non_empty_str(payload.get("compaction_response_id"))
                latest = payload.get("latest_token_usage_record")
                if cid and isinstance(latest, dict):
                    usage = parse_codex_usage(latest.get("usage"))
                    if usage is not None and not usage_zero(usage):
                        rec_sid = non_empty_str(latest.get("session_id")) or session_id
                        key = f"{rec_sid}\\x00{cid}"
                        if key not in seen_resp:
                            seen_resp.add(key)
                            if ts_dt is not None:
                                m = non_empty_str(latest.get("model")) or current_model
                                tid = non_empty_str(latest.get("turn_id")) or current_turn
                                append_event(usage, f"codex:{rec_sid}:{cid}", ts_dt, m, tid)
                continue

            if top_type == "event_msg" and pt == "token_count" and payload:
                info = payload.get("info")
                if not isinstance(info, dict):
                    continue
                total = parse_codex_usage(info.get("total_token_usage"))
                last = parse_codex_usage(info.get("last_token_usage"))
                match_last = (last is not None and last_rec_usage is not None and last == last_rec_usage)
                match_tt = (total is not None and last_rec_tt is not None and total == last_rec_tt)
                if match_last or match_tt:
                    if total is not None:
                        prev_total = total
                    last_rec_usage = None
                    last_rec_tt = None
                    continue
                last_rec_usage = None
                last_rec_tt = None
                if total is not None and prev_total is not None and total == prev_total:
                    continue
                resolved = None
                if last is not None:
                    resolved = None if usage_zero(last) else last
                elif total is not None:
                    if prev_total is not None and usage_covers(total, prev_total):
                        delta = usage_minus(total, prev_total)
                        resolved = None if usage_zero(delta) else delta
                    else:
                        resolved = None if usage_zero(total) else total
                if total is not None:
                    prev_total = total
                if resolved is None or ts_dt is None:
                    continue
                fallback_counter += 1
                append_event(resolved, f"codex:{session_id}:tc:{fallback_counter}", ts_dt, current_model, current_turn)

    return events


def main():
    unchanged = []
    updated = {}

    codex_root = os.path.join(HOME, ".codex", "sessions")
    if os.path.isdir(codex_root):
        for p in sorted(glob.glob(os.path.join(codex_root, "**", "*.jsonl"), recursive=True)):
            if not os.path.isfile(p):
                continue
            try:
                st = os.stat(p)
            except Exception:
                continue
            prev = MANIFEST.get(p)
            if prev and prev[0] == st.st_size and abs(prev[1] - st.st_mtime) < 0.001:
                unchanged.append(p)
                continue
            fb_sid = os.path.splitext(os.path.basename(p))[0]
            try:
                evs = parse_codex_rollout(p, fb_sid)
                updated[p] = {"size": st.st_size, "mtime": st.st_mtime, "source": "codex", "events": evs}
            except Exception:
                pass

    for rel, tag in ((".gemini/antigravity", "app"), (".gemini/antigravity-insiders", "insiders"), (".gemini/antigravity-cli", "cli")):
        root = os.path.join(HOME, rel)
        brain = os.path.join(root, "brain")
        convs = os.path.join(root, "conversations")
        if not os.path.isdir(brain):
            continue
        for name in sorted(os.listdir(brain)):
            if name.startswith("."):
                continue
            tp = os.path.join(brain, name, ".system_generated", "logs", "transcript_full.jsonl")
            if not os.path.isfile(tp):
                continue
            db_candidate = os.path.join(convs, name + ".db")
            db_path = db_candidate if os.path.exists(db_candidate) else None
            try:
                st = os.stat(tp)
                eff_mtime = st.st_mtime
                if db_path:
                    try:
                        eff_mtime = max(eff_mtime, os.stat(db_path).st_mtime)
                    except Exception:
                        pass
            except Exception:
                continue
            prev = MANIFEST.get(tp)
            if prev and prev[0] == st.st_size and abs(prev[1] - eff_mtime) < 0.001:
                unchanged.append(tp)
                continue
            try:
                evs = parse_agy_transcript(tp, f"{tag}:{name}", db_path)
                updated[tp] = {"size": st.st_size, "mtime": eff_mtime, "source": "antigravity", "events": evs}
            except Exception:
                pass

    print(json.dumps({"version": 1, "unchanged": unchanged, "updated": updated}, separators=(",", ":")))


main()
"""
    }

    // MARK: - Private Helpers

    private static func collectStats(
        from entries: [String: CachedRemoteFileEntry],
        host: RemoteHostConfig
    ) -> (events: [TokenUsageEvent], codexFiles: Int, agyFiles: Int) {
        var events: [TokenUsageEvent] = []
        var codexFiles = 0
        var agyFiles = 0
        for entry in entries.values {
            if entry.source == .codex { codexFiles += 1 }
            if entry.source == .antigravity { agyFiles += 1 }
            for var ev in entry.events {
                // Keep display name synced if the user renamed the host
                ev.hostId = host.hostKey
                ev.hostName = host.name
                events.append(ev)
            }
        }
        return (events, codexFiles, agyFiles)
    }

    private static func buildManifestJSON(from entries: [String: CachedRemoteFileEntry]) -> String {
        var manifest: [String: [Any]] = [:]
        for (path, entry) in entries {
            manifest[path] = [entry.fileSize, entry.modifiedAtEpoch]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: manifest),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func loadCache(from url: URL) -> RemoteTokenDiskCache {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return .empty()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let loaded = try? decoder.decode(RemoteTokenDiskCache.self, from: data),
              loaded.version == RemoteTokenDiskCache.currentVersion else {
            return .empty()
        }
        return loaded
    }

    private static func saveCache(_ cache: RemoteTokenDiskCache, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(cache) else { return }
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? data.write(to: url, options: .atomic)
    }

    private struct ProcessResult: Sendable {
        let stdout: String
        let stderr: String
        let exitCode: Int32
        let timedOut: Bool
    }

    private static func runSSH(
        target: String,
        port: Int,
        remoteCommand: String,
        stdinData: Data?,
        timeoutSeconds: TimeInterval
    ) async -> ProcessResult {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: sshExecutable)
            var args = [
                "-o", "BatchMode=yes",
                "-o", "ConnectTimeout=5",
                "-o", "ServerAliveInterval=5",
                "-o", "ServerAliveCountMax=2",
                "-o", "StrictHostKeyChecking=accept-new"
            ]
            if port != 22 && (1...65535).contains(port) {
                args.append(contentsOf: ["-p", String(port)])
            }
            args.append(target)
            args.append(remoteCommand)
            process.arguments = args

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            let stdinPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = stdinPipe

            final class SSHState: @unchecked Sendable {
                let lock = NSLock()
                var finished = false
                var timedOut = false
                var stdoutData = Data()
                var stderrData = Data()
            }
            let state = SSHState()

            let finishOnce: (ProcessResult) -> Void = { result in
                state.lock.lock()
                defer { state.lock.unlock() }
                guard !state.finished else { return }
                state.finished = true
                continuation.resume(returning: result)
            }

            let timeoutItem = DispatchWorkItem {
                state.lock.lock()
                state.timedOut = true
                state.lock.unlock()
                if process.isRunning {
                    process.terminate()
                }
                finishOnce(ProcessResult(stdout: "", stderr: "SSH 执行超时（超过 \(Int(timeoutSeconds)) 秒）", exitCode: -1, timedOut: true))
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

            // Read stdout/stderr concurrently on background queues to prevent pipe buffer deadlocks
            let readGroup = DispatchGroup()

            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                state.lock.lock()
                state.stdoutData = data
                state.lock.unlock()
                readGroup.leave()
            }
            readGroup.enter()
            DispatchQueue.global(qos: .utility).async {
                let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                state.lock.lock()
                state.stderrData = data
                state.lock.unlock()
                readGroup.leave()
            }

            process.terminationHandler = { proc in
                timeoutItem.cancel()
                readGroup.wait()
                state.lock.lock()
                let didTimeout = state.timedOut
                let outData = state.stdoutData
                let errData = state.stderrData
                state.lock.unlock()
                if didTimeout { return }
                let outStr = String(data: outData, encoding: .utf8) ?? ""
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                finishOnce(ProcessResult(stdout: outStr, stderr: errStr, exitCode: proc.terminationStatus, timedOut: false))
            }

            do {
                try process.run()
                if let stdinData = stdinData, !stdinData.isEmpty {
                    DispatchQueue.global(qos: .utility).async {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                } else {
                    try? stdinPipe.fileHandleForWriting.close()
                }
            } catch {
                timeoutItem.cancel()
                finishOnce(ProcessResult(stdout: "", stderr: error.localizedDescription, exitCode: -1, timedOut: false))
            }
        }
    }

    private static func formatSSHError(result: ProcessResult) -> String {
        if result.timedOut {
            return result.stderr
        }
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if err.localizedCaseInsensitiveContains("no route to host")
            || err.localizedCaseInsensitiveContains("operation not permitted")
            || err.localizedCaseInsensitiveContains("broken pipe") {
            return "局域网访问被 macOS 拦截或连接中断，请在「系统设置 → 隐私与安全性 → 本地网络」允许 AI Quota Bar 后重试"
        }
        if !err.isEmpty {
            let lastLine = err.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? err
            return lastLine.isEmpty ? "SSH 失败 (exit \(result.exitCode))" : lastLine
        }
        return "SSH 连接或解析失败 (exit \(result.exitCode))"
    }

    private static func parseInt(_ value: Any?) -> Int? {
        if value is NSNull || value == nil { return nil }
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.intValue
        }
        if let s = value as? String {
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
