import Foundation

public struct ModelPrice: Codable, Equatable, Sendable {
    public var inputPerM: Double
    public var outputPerM: Double
    public var cacheReadPerM: Double
    public var cacheWritePerM: Double
    public var longContextThreshold: Int?
    public var overInputPerM: Double?
    public var overOutputPerM: Double?
    public var overCacheReadPerM: Double?
    public var overCacheWritePerM: Double?

    public init(
        inputPerM: Double,
        outputPerM: Double,
        cacheReadPerM: Double,
        cacheWritePerM: Double = 0,
        longContextThreshold: Int? = nil,
        overInputPerM: Double? = nil,
        overOutputPerM: Double? = nil,
        overCacheReadPerM: Double? = nil,
        overCacheWritePerM: Double? = nil
    ) {
        self.inputPerM = inputPerM
        self.outputPerM = outputPerM
        self.cacheReadPerM = cacheReadPerM
        self.cacheWritePerM = cacheWritePerM
        self.longContextThreshold = longContextThreshold
        self.overInputPerM = overInputPerM
        self.overOutputPerM = overOutputPerM
        self.overCacheReadPerM = overCacheReadPerM
        self.overCacheWritePerM = overCacheWritePerM
    }

    public func effectiveRates(forPromptTokens promptTokens: Int) -> (input: Double, output: Double, cacheRead: Double, cacheWrite: Double) {
        if let threshold = longContextThreshold, promptTokens > threshold {
            return (
                input: overInputPerM ?? inputPerM,
                output: overOutputPerM ?? outputPerM,
                cacheRead: overCacheReadPerM ?? cacheReadPerM,
                cacheWrite: overCacheWritePerM ?? cacheWritePerM
            )
        }
        return (inputPerM, outputPerM, cacheReadPerM, cacheWritePerM)
    }
}

private struct ModelPricingDiskCache: Codable {
    var version: Int
    var fetchedAt: Date
    var prices: [String: ModelPrice]

    static let currentVersion = 1
}

public enum ModelPricingCatalog {
    public static let modelsDevURL = URL(string: "https://models.dev/api.json")!
    private static let refreshInterval: TimeInterval = 24 * 3600

    private static let stripSuffixes = [
        "-minimal", "-low", "-medium", "-high", "-xhigh", "-max",
        "-tiered", "-preview", "-latest", "-customtools", "-healthcare"
    ]

    /// Built-in default API prices (USD per 1M tokens), aligned with models.dev.
    public static let builtInPrices: [String: ModelPrice] = [
        // OpenAI / Codex
        "gpt-6.3-astra": ModelPrice(inputPerM: 8, outputPerM: 40, cacheReadPerM: 0.4, cacheWritePerM: 10, longContextThreshold: 272_000, overInputPerM: 16, overOutputPerM: 60, overCacheReadPerM: 0.8, overCacheWritePerM: 20),
        "gpt-6.2-astra": ModelPrice(inputPerM: 8, outputPerM: 40, cacheReadPerM: 0.4, cacheWritePerM: 10, longContextThreshold: 272_000, overInputPerM: 16, overOutputPerM: 60, overCacheReadPerM: 0.8, overCacheWritePerM: 20),
        "gpt-6-astra": ModelPrice(inputPerM: 10, outputPerM: 50, cacheReadPerM: 1.0, cacheWritePerM: 12.5, longContextThreshold: 272_000, overInputPerM: 20, overOutputPerM: 75, overCacheReadPerM: 2.0, overCacheWritePerM: 25),
        "gpt-6.2-sol": ModelPrice(inputPerM: 2, outputPerM: 10, cacheReadPerM: 0.1, cacheWritePerM: 2.5, longContextThreshold: 272_000, overInputPerM: 4, overOutputPerM: 15, overCacheReadPerM: 0.2, overCacheWritePerM: 5),
        "gpt-6.1-sol": ModelPrice(inputPerM: 2, outputPerM: 10, cacheReadPerM: 0.1, cacheWritePerM: 2.5, longContextThreshold: 272_000, overInputPerM: 4, overOutputPerM: 15, overCacheReadPerM: 0.2, overCacheWritePerM: 5),
        "gpt-6-sol": ModelPrice(inputPerM: 2, outputPerM: 10, cacheReadPerM: 0.2, cacheWritePerM: 2.5, longContextThreshold: 272_000, overInputPerM: 4, overOutputPerM: 15, overCacheReadPerM: 0.4, overCacheWritePerM: 5),
        "gpt-6.1-terra": ModelPrice(inputPerM: 1, outputPerM: 5, cacheReadPerM: 0.05, cacheWritePerM: 1.25, longContextThreshold: 272_000, overInputPerM: 2, overOutputPerM: 7.5, overCacheReadPerM: 0.1, overCacheWritePerM: 2.5),
        "gpt-6-luna": ModelPrice(inputPerM: 0.1, outputPerM: 0.5, cacheReadPerM: 0.01, cacheWritePerM: 0.125, longContextThreshold: 272_000, overInputPerM: 0.2, overOutputPerM: 0.75, overCacheReadPerM: 0.02, overCacheWritePerM: 0.25),
        "gpt-5.6": ModelPrice(inputPerM: 5, outputPerM: 30, cacheReadPerM: 0.5, cacheWritePerM: 6.25, longContextThreshold: 272_000, overInputPerM: 10, overOutputPerM: 45, overCacheReadPerM: 1, overCacheWritePerM: 12.5),
        "gpt-5.6-sol": ModelPrice(inputPerM: 5, outputPerM: 30, cacheReadPerM: 0.5, cacheWritePerM: 6.25, longContextThreshold: 272_000, overInputPerM: 10, overOutputPerM: 45, overCacheReadPerM: 1, overCacheWritePerM: 12.5),
        "gpt-5.6-terra": ModelPrice(inputPerM: 2, outputPerM: 12, cacheReadPerM: 0.2, cacheWritePerM: 2.5, longContextThreshold: 272_000, overInputPerM: 4, overOutputPerM: 18, overCacheReadPerM: 0.4, overCacheWritePerM: 5),
        "gpt-5.6-luna": ModelPrice(inputPerM: 0.2, outputPerM: 1.2, cacheReadPerM: 0.02, cacheWritePerM: 0.25, longContextThreshold: 272_000, overInputPerM: 0.4, overOutputPerM: 1.8, overCacheReadPerM: 0.04, overCacheWritePerM: 0.5),
        "gpt-5.5": ModelPrice(inputPerM: 5, outputPerM: 30, cacheReadPerM: 0.5, longContextThreshold: 272_000, overInputPerM: 10, overOutputPerM: 45, overCacheReadPerM: 1),
        "gpt-5.4": ModelPrice(inputPerM: 2.5, outputPerM: 15, cacheReadPerM: 0.25, longContextThreshold: 272_000, overInputPerM: 5, overOutputPerM: 22.5, overCacheReadPerM: 0.5),
        "gpt-5.4-mini": ModelPrice(inputPerM: 0.75, outputPerM: 4.5, cacheReadPerM: 0.075),
        "gpt-5.4-nano": ModelPrice(inputPerM: 0.2, outputPerM: 1.25, cacheReadPerM: 0.02),
        "gpt-5.3-codex": ModelPrice(inputPerM: 1.75, outputPerM: 14, cacheReadPerM: 0.175),
        "gpt-5.2-codex": ModelPrice(inputPerM: 1.75, outputPerM: 14, cacheReadPerM: 0.175),
        "gpt-5.2": ModelPrice(inputPerM: 1.75, outputPerM: 14, cacheReadPerM: 0.175),
        "gpt-5.1-codex": ModelPrice(inputPerM: 1.25, outputPerM: 10, cacheReadPerM: 0.125),
        "gpt-5.1": ModelPrice(inputPerM: 1.25, outputPerM: 10, cacheReadPerM: 0.125),
        "gpt-5-codex": ModelPrice(inputPerM: 1.25, outputPerM: 10, cacheReadPerM: 0.125),
        "gpt-5": ModelPrice(inputPerM: 1.25, outputPerM: 10, cacheReadPerM: 0.125),
        "gpt-5-mini": ModelPrice(inputPerM: 0.25, outputPerM: 2, cacheReadPerM: 0.025),
        "gpt-5-nano": ModelPrice(inputPerM: 0.05, outputPerM: 0.4, cacheReadPerM: 0.005),
        "o3": ModelPrice(inputPerM: 2, outputPerM: 8, cacheReadPerM: 0.5),
        "o4-mini": ModelPrice(inputPerM: 1.1, outputPerM: 4.4, cacheReadPerM: 0.275),

        // Google Gemini / Antigravity
        "gemini-4-neon": ModelPrice(inputPerM: 3, outputPerM: 15, cacheReadPerM: 0.15),
        "gemini-4-hydrogen": ModelPrice(inputPerM: 1.5, outputPerM: 7.5, cacheReadPerM: 0.075),
        "gemini-helium": ModelPrice(inputPerM: 1.5, outputPerM: 7.5, cacheReadPerM: 0.075),
        "gemini-4-argon": ModelPrice(inputPerM: 4, outputPerM: 20, cacheReadPerM: 0.2),
        "gemini-4-carbon": ModelPrice(inputPerM: 4, outputPerM: 20, cacheReadPerM: 0.2),
        "gemini-3.8-flash": ModelPrice(inputPerM: 0.75, outputPerM: 3.75, cacheReadPerM: 0.075),
        "gemini-3.7-flash": ModelPrice(inputPerM: 0.75, outputPerM: 3.75, cacheReadPerM: 0.075),
        "gemini-3.6-flash": ModelPrice(inputPerM: 0.75, outputPerM: 3.75, cacheReadPerM: 0.075),
        "gemini-3.5-flash": ModelPrice(inputPerM: 1.5, outputPerM: 9, cacheReadPerM: 0.15),
        "gemini-3.5-flash-lite": ModelPrice(inputPerM: 0.3, outputPerM: 2.5, cacheReadPerM: 0.03),
        "gemini-3.1-pro": ModelPrice(inputPerM: 2, outputPerM: 12, cacheReadPerM: 0.2, longContextThreshold: 200_000, overInputPerM: 4, overOutputPerM: 18, overCacheReadPerM: 0.4),
        "gemini-3-pro": ModelPrice(inputPerM: 2, outputPerM: 12, cacheReadPerM: 0.2, longContextThreshold: 200_000, overInputPerM: 4, overOutputPerM: 18, overCacheReadPerM: 0.4),
        "gemini-3-flash": ModelPrice(inputPerM: 0.5, outputPerM: 3, cacheReadPerM: 0.05),
        "gemini-2.5-pro": ModelPrice(inputPerM: 0.75, outputPerM: 3.75, cacheReadPerM: 0.075),
        "gemini-2.5-flash": ModelPrice(inputPerM: 0.3, outputPerM: 2.5, cacheReadPerM: 0.03),

        // Anthropic Claude (for third-party models in AGY)
        "claude-opus-5-5": ModelPrice(inputPerM: 4, outputPerM: 20, cacheReadPerM: 0.2, cacheWritePerM: 5),
        "claude-opus-5": ModelPrice(inputPerM: 5, outputPerM: 25, cacheReadPerM: 0.5, cacheWritePerM: 6.25),
        "claude-opus-4-8": ModelPrice(inputPerM: 5, outputPerM: 25, cacheReadPerM: 0.5, cacheWritePerM: 6.25),
        "claude-opus-4-7": ModelPrice(inputPerM: 5, outputPerM: 25, cacheReadPerM: 0.5, cacheWritePerM: 6.25),
        "claude-opus-4-6": ModelPrice(inputPerM: 5, outputPerM: 25, cacheReadPerM: 0.5, cacheWritePerM: 6.25),
        "claude-opus-4-5": ModelPrice(inputPerM: 5, outputPerM: 25, cacheReadPerM: 0.5, cacheWritePerM: 6.25),
        "claude-sonnet-5-5": ModelPrice(inputPerM: 2, outputPerM: 10, cacheReadPerM: 0.1, cacheWritePerM: 2.5),
        "claude-sonnet-5": ModelPrice(inputPerM: 2, outputPerM: 10, cacheReadPerM: 0.2, cacheWritePerM: 2.5),
        "claude-sonnet-4-6": ModelPrice(inputPerM: 3, outputPerM: 15, cacheReadPerM: 0.3, cacheWritePerM: 3.75),
        "claude-sonnet-4-5": ModelPrice(inputPerM: 3, outputPerM: 15, cacheReadPerM: 0.3, cacheWritePerM: 3.75)
    ]

    public static func price(for model: String, overrides: [String: ModelPrice] = [:]) -> ModelPrice? {
        let candidates = normalizedCandidates(for: model)
        for key in candidates {
            if let override = overrides[key] {
                return override
            }
            if let builtIn = builtInPrices[key] {
                return builtIn
            }
        }
        return nil
    }

    public static func estimateCost(
        for event: TokenUsageEvent,
        overrides: [String: ModelPrice] = [:]
    ) -> (costUSD: Double, savedUSD: Double)? {
        guard let modelPrice = price(for: event.model, overrides: overrides) else {
            return nil
        }
        let promptTokens = event.inputTokens + event.cacheReadTokens + event.cacheWriteTokens
        let rates = modelPrice.effectiveRates(forPromptTokens: promptTokens)
        let scale = 1_000_000.0
        let cost = (
            Double(event.inputTokens) * rates.input
                + Double(event.cacheReadTokens) * rates.cacheRead
                + Double(event.cacheWriteTokens) * rates.cacheWrite
                + Double(event.outputTokens) * rates.output
        ) / scale
        let saved = max(0, Double(event.cacheReadTokens) * (rates.input - rates.cacheRead) / scale)
        return (cost, saved)
    }

    private static func normalizedCandidates(for raw: String) -> [String] {
        var current = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let slash = current.lastIndex(of: "/") {
            current = String(current[current.index(after: slash)...])
        }
        guard !current.isEmpty else { return [] }

        var candidates: [String] = []
        var seen = Set<String>()
        func add(_ s: String) {
            if !s.isEmpty && !seen.contains(s) {
                seen.insert(s)
                candidates.append(s)
            }
        }

        add(current)

        // Iteratively strip trailing known modifiers and 8-digit date suffixes (e.g. -20251101)
        var changed = true
        while changed {
            changed = false
            for suffix in stripSuffixes {
                if current.hasSuffix(suffix) && current.count > suffix.count {
                    current = String(current.dropLast(suffix.count))
                    add(current)
                    changed = true
                }
            }
            if current.count > 9 {
                let tail = current.suffix(9)
                if tail.first == "-", tail.dropFirst().allSatisfy(\.isNumber) {
                    current = String(current.dropLast(9))
                    add(current)
                    changed = true
                }
            }
        }

        return candidates
    }

    // MARK: - Dynamic models.dev Sync & Disk Cache

    public static func parseModelsDevJSON(_ data: Data) -> [String: ModelPrice] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return [:]
        }
        var result: [String: ModelPrice] = [:]
        for providerKey in ["openai", "google", "anthropic"] {
            guard let providerObj = root[providerKey] as? [String: Any],
                  let modelsObj = providerObj["models"] as? [String: Any] else {
                continue
            }
            for (modelId, rawModel) in modelsObj {
                guard let modelObj = rawModel as? [String: Any],
                      let costObj = modelObj["cost"] as? [String: Any],
                      let input = ProviderNetworkHelper.parseFlexibleDouble(costObj["input"]),
                      let output = ProviderNetworkHelper.parseFlexibleDouble(costObj["output"]),
                      input >= 0, output >= 0 else {
                    continue
                }
                let cacheRead = ProviderNetworkHelper.parseFlexibleDouble(costObj["cache_read"]) ?? 0
                let cacheWrite = ProviderNetworkHelper.parseFlexibleDouble(costObj["cache_write"]) ?? 0

                var threshold: Int?
                var overIn: Double?
                var overOut: Double?
                var overCR: Double?
                var overCW: Double?

                if let tiers = costObj["tiers"] as? [[String: Any]] {
                    for tier in tiers {
                        if let tierMeta = tier["tier"] as? [String: Any],
                           (tierMeta["type"] as? String) == "context",
                           let size = ProviderNetworkHelper.parseFlexibleDouble(tierMeta["size"]) {
                            threshold = Int(size)
                            overIn = ProviderNetworkHelper.parseFlexibleDouble(tier["input"])
                            overOut = ProviderNetworkHelper.parseFlexibleDouble(tier["output"])
                            overCR = ProviderNetworkHelper.parseFlexibleDouble(tier["cache_read"])
                            overCW = ProviderNetworkHelper.parseFlexibleDouble(tier["cache_write"])
                            break
                        }
                    }
                } else if let over200 = costObj["context_over_200k"] as? [String: Any] {
                    threshold = 200_000
                    overIn = ProviderNetworkHelper.parseFlexibleDouble(over200["input"])
                    overOut = ProviderNetworkHelper.parseFlexibleDouble(over200["output"])
                    overCR = ProviderNetworkHelper.parseFlexibleDouble(over200["cache_read"])
                    overCW = ProviderNetworkHelper.parseFlexibleDouble(over200["cache_write"])
                }

                let normalizedKey = modelId.lowercased()
                result[normalizedKey] = ModelPrice(
                    inputPerM: input,
                    outputPerM: output,
                    cacheReadPerM: cacheRead,
                    cacheWritePerM: cacheWrite,
                    longContextThreshold: threshold,
                    overInputPerM: overIn,
                    overOutputPerM: overOut,
                    overCacheReadPerM: overCR,
                    overCacheWritePerM: overCW
                )
            }
        }
        return result
    }

    public static func loadCachedPrices(from url: URL, now: Date = Date()) -> (prices: [String: ModelPrice], isFresh: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return ([:], false)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cache = try? decoder.decode(ModelPricingDiskCache.self, from: data),
              cache.version == ModelPricingDiskCache.currentVersion else {
            return ([:], false)
        }
        let isFresh = now.timeIntervalSince(cache.fetchedAt) < refreshInterval
        return (cache.prices, isFresh)
    }

    public static func saveCachedPrices(_ prices: [String: ModelPrice], to url: URL, now: Date = Date()) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = ModelPricingDiskCache(version: ModelPricingDiskCache.currentVersion, fetchedAt: now, prices: prices)
        guard let data = try? encoder.encode(payload) else { return }
        let dir = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try? data.write(to: url, options: .atomic)
    }

    public static func refreshPricesIfNeeded(
        cacheURL: URL,
        session: URLSession = ProviderNetworkHelper.makeDefaultSession(),
        now: Date = Date()
    ) async -> [String: ModelPrice]? {
        let cached = loadCachedPrices(from: cacheURL, now: now)
        if cached.isFresh && !cached.prices.isEmpty {
            return cached.prices
        }

        var request = URLRequest(url: modelsDevURL)
        request.timeoutInterval = 15
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return cached.prices.isEmpty ? nil : cached.prices
        }

        let parsed = parseModelsDevJSON(data)
        guard !parsed.isEmpty else {
            return cached.prices.isEmpty ? nil : cached.prices
        }
        saveCachedPrices(parsed, to: cacheURL, now: now)
        return parsed
    }
}
