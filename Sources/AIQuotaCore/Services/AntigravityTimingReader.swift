import Foundation
import SQLite3

public enum AntigravityTimingReader {
    public struct StepTiming: Equatable, Sendable {
        public let durationMs: Int
        public let ttftMs: Int?

        public init(durationMs: Int, ttftMs: Int?) {
            self.durationMs = durationMs
            self.ttftMs = ttftMs
        }
    }

    public static func readStepTimings(dbPath: String) -> [Int: StepTiming] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: dbPath) else { return [:] }

        let fileURI = URL(fileURLWithPath: dbPath).absoluteString
        let hasWal = fm.fileExists(atPath: dbPath + "-wal")

        if hasWal {
            // Live WAL database: open normally first, fall back to immutable if SHM cannot be created in read-only mode
            if let live = queryStepTimings(uri: "\(fileURI)?mode=ro") {
                return live
            }
        }
        return queryStepTimings(uri: "\(fileURI)?mode=ro&immutable=1") ?? [:]
    }

    private static func queryStepTimings(uri: String) -> [Int: StepTiming]? {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &db, flags, nil) == SQLITE_OK, let db = db else {
            if let db = db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 100)

        var stmt: OpaquePointer?
        let query = "SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt = stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        var result: [Int: StepTiming] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let idx = Int(sqlite3_column_int64(stmt, 0))
            guard let ptr = sqlite3_column_blob(stmt, 1) else { continue }
            let len = Int(sqlite3_column_bytes(stmt, 1))
            guard len > 0 else { continue }
            let data = Data(bytes: ptr, count: len)
            if let timing = parseStepMetadataProtobuf(data) {
                result[idx] = timing
            }
        }
        return result
    }

    /// Parses exa.cortex_pb.CortexStepMetadata fields:
    ///   1 = created_at (google.protobuf.Timestamp)
    ///   6 = viewable_at (first viewable token/content)
    ///   7 = finished_generating_at
    public static func parseStepMetadataProtobuf(_ data: Data) -> StepTiming? {
        var createdAt: TimeInterval?
        var viewableAt: TimeInterval?
        var finishedAt: TimeInterval?

        walkProtobuf(data) { fieldNumber, _, bytes in
            guard let bytes = bytes else { return }
            switch fieldNumber {
            case 1:
                createdAt = parseTimestamp(bytes)
            case 6:
                viewableAt = parseTimestamp(bytes)
            case 7:
                finishedAt = parseTimestamp(bytes)
            default:
                break
            }
        }

        guard let t1 = createdAt, let t7 = finishedAt, t7 > t1 else {
            return nil
        }

        let durationMs = Int(((t7 - t1) * 1000.0).rounded())
        guard (1...600_000).contains(durationMs) else {
            return nil
        }

        var ttftMs: Int?
        if let t6 = viewableAt, t6 >= t1, t6 <= t7 {
            ttftMs = Int(((t6 - t1) * 1000.0).rounded())
        }

        return StepTiming(durationMs: durationMs, ttftMs: ttftMs)
    }

    private static func parseTimestamp(_ data: Data) -> TimeInterval? {
        var seconds: UInt64 = 0
        var nanos: UInt64 = 0

        walkProtobuf(data) { fieldNumber, varint, bytes in
            guard bytes == nil else { return }
            if fieldNumber == 1 {
                seconds = varint
            } else if fieldNumber == 2 {
                nanos = varint
            }
        }

        guard seconds > 1_000_000_000 else { return nil }
        return TimeInterval(seconds) + TimeInterval(nanos) / 1_000_000_000.0
    }

    private static func walkProtobuf(_ data: Data, handler: (_ fieldNumber: Int, _ varint: UInt64, _ bytes: Data?) -> Void) {
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuffer.count
            var i = 0

            func readVarint() -> UInt64? {
                var result: UInt64 = 0
                var shift: UInt64 = 0
                while i < count {
                    let b = base[i]
                    i += 1
                    result |= UInt64(b & 0x7F) << shift
                    if (b & 0x80) == 0 {
                        return result
                    }
                    shift += 7
                    if shift >= 64 { return nil }
                }
                return nil
            }

            while i < count {
                guard let tag = readVarint() else { break }
                let fieldNumber = Int(tag >> 3)
                let wireType = Int(tag & 0x07)
                guard fieldNumber > 0 else { break }

                switch wireType {
                case 0: // Varint
                    guard let v = readVarint() else { return }
                    handler(fieldNumber, v, nil)
                case 1: // 64-bit fixed
                    if i + 8 > count { return }
                    i += 8
                case 2: // Length-delimited
                    guard let lenU64 = readVarint(), lenU64 <= UInt64(count - i) else { return }
                    let len = Int(lenU64)
                    let slice = Data(bytes: base.advanced(by: i), count: len)
                    i += len
                    handler(fieldNumber, 0, slice)
                case 5: // 32-bit fixed
                    if i + 4 > count { return }
                    i += 4
                default:
                    return
                }
            }
        }
    }
}
