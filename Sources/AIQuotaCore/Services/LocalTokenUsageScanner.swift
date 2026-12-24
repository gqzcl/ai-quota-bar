import Foundation

private struct CachedTokenFileEntry: Codable {
    var fileSize: Int64
    var modifiedAtEpoch: TimeInterval
    var events: [TokenUsageEvent]
}

private struct TokenUsageDiskCache: Codable {
    var version: Int
    var entries: [String: CachedTokenFileEntry]

    static let currentVersion = 2

    static func empty() -> TokenUsageDiskCache {
        TokenUsageDiskCache(version: currentVersion, entries: [:])
    }
}

public enum LocalTokenUsageScanner {
    public static func scan(
        cacheURL: URL? = nil,
        homeDirectory: String = NSHomeDirectory(),
        now: Date = Date()
    ) -> TokenUsageScanResult {
        let fm = FileManager.default
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var cache: TokenUsageDiskCache = .empty()
        if let cacheURL = cacheURL,
           fm.fileExists(atPath: cacheURL.path),
           let data = try? Data(contentsOf: cacheURL),
           let loaded = try? decoder.decode(TokenUsageDiskCache.self, from: data),
           loaded.version == TokenUsageDiskCache.currentVersion {
            cache = loaded
        }

        let codexFiles = findCodexRolloutFiles(homeDirectory: homeDirectory, fileManager: fm)
        let agyFiles = findAntigravityTranscriptFiles(homeDirectory: homeDirectory, fileManager: fm)

        var newEntries: [String: CachedTokenFileEntry] = [:]
        var allEvents: [TokenUsageEvent] = []
        var cacheDirty = false

        func process(path: String, parse: (Data) -> [TokenUsageEvent]) {
            guard let attrs = try? fm.attributesOfItem(atPath: path) else { return }
            let fileSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0

            if let cached = cache.entries[path],
               cached.fileSize == fileSize,
               abs(cached.modifiedAtEpoch - modified) < 0.0005 {
                newEntries[path] = cached
                allEvents.append(contentsOf: cached.events)
                return
            }

            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return }
            let parsed = parse(data)
            newEntries[path] = CachedTokenFileEntry(fileSize: fileSize, modifiedAtEpoch: modified, events: parsed)
            allEvents.append(contentsOf: parsed)
            cacheDirty = true
        }

        for file in codexFiles {
            let fallbackId = URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            process(path: file) { data in
                LocalTokenUsageParser.parseCodexRollout(data: data, fallbackSessionId: fallbackId)
            }
        }

        for item in agyFiles {
            process(path: item.path) { data in
                let timings = item.conversationDBPath.map { AntigravityTimingReader.readStepTimings(dbPath: $0) } ?? [:]
                return LocalTokenUsageParser.parseAntigravityTranscript(
                    data: data,
                    conversationId: item.conversationId,
                    stepTimings: timings
                )
            }
        }

        if newEntries.count != cache.entries.count {
            cacheDirty = true
        }

        if cacheDirty, let cacheURL = cacheURL {
            let updatedCache = TokenUsageDiskCache(version: TokenUsageDiskCache.currentVersion, entries: newEntries)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            if let encoded = try? encoder.encode(updatedCache) {
                let dir = cacheURL.deletingLastPathComponent()
                if !fm.fileExists(atPath: dir.path) {
                    try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                try? encoded.write(to: cacheURL, options: .atomic)
            }
        }

        return TokenUsageScanResult(
            events: allEvents,
            codexFileCount: codexFiles.count,
            antigravityFileCount: agyFiles.count,
            scannedAt: now
        )
    }

    private static func findCodexRolloutFiles(homeDirectory: String, fileManager: FileManager) -> [String] {
        let rootPath = (homeDirectory as NSString).appendingPathComponent(".codex/sessions")
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: rootPath, isDirectory: &isDir), isDir.boolValue else {
            return []
        }

        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [String] = []
        for case let url as URL in enumerator {
            if url.pathExtension.lowercased() == "jsonl" {
                let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isFile {
                    files.append(url.path)
                }
            }
        }
        return files.sorted()
    }

    private struct AntigravityTranscriptFile {
        let path: String
        let conversationId: String
        let conversationDBPath: String?
    }

    private static func findAntigravityTranscriptFiles(homeDirectory: String, fileManager: FileManager) -> [AntigravityTranscriptFile] {
        let bases = [
            (".gemini/antigravity", "app"),
            (".gemini/antigravity-insiders", "insiders"),
            (".gemini/antigravity-cli", "cli")
        ]

        var results: [AntigravityTranscriptFile] = []
        for (relRoot, tag) in bases {
            let rootPath = (homeDirectory as NSString).appendingPathComponent(relRoot)
            let brainPath = (rootPath as NSString).appendingPathComponent("brain")
            let conversationsPath = (rootPath as NSString).appendingPathComponent("conversations")
            guard let children = try? fileManager.contentsOfDirectory(atPath: brainPath) else { continue }
            for convName in children.sorted() where !convName.hasPrefix(".") {
                let transcriptPath = (brainPath as NSString)
                    .appendingPathComponent(convName)
                    .appending("/.system_generated/logs/transcript_full.jsonl")
                if fileManager.fileExists(atPath: transcriptPath) {
                    let dbCandidate = (conversationsPath as NSString).appendingPathComponent("\(convName).db")
                    let dbPath = fileManager.fileExists(atPath: dbCandidate) ? dbCandidate : nil
                    results.append(AntigravityTranscriptFile(
                        path: transcriptPath,
                        conversationId: "\(tag):\(convName)",
                        conversationDBPath: dbPath
                    ))
                }
            }
        }
        return results
    }
}
