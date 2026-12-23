import Foundation

public struct AntigravityProvider: QuotaProviderClient {
    public let providerType: ProviderType = .antigravity

    public static let installCommand = "curl -fsSL https://antigravity.google/cli/install.sh | bash"

    public init() {}

    public static func resolveBinaryPath(customPath: String? = nil, homeDirectory: String = NSHomeDirectory()) -> String? {
        let fm = FileManager.default
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let expanded = NSString(string: custom).expandingTildeInPath
            if fm.isExecutableFile(atPath: expanded) {
                return expanded
            }
            return nil
        }

        let candidates = [
            (homeDirectory as NSString).appendingPathComponent(".local/bin/agy"),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?, session: URLSession) async -> QuotaSnapshot {
        guard account.authMode == .localCLI else {
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("Google Antigravity 仅支持通过本地 agy CLI 查询额度")
            )
        }

        guard let binaryPath = Self.resolveBinaryPath(customPath: account.customCredentialPath) else {
            return QuotaSnapshot(
                accountId: account.id,
                status: .needsAuth("未检测到 agy CLI。请在终端运行 \(Self.installCommand) 安装并运行 agy 登录")
            )
        }

        do {
            let result = try await runAgyUsage(binaryPath: binaryPath, timeoutSeconds: 15)
            let combinedLower = (result.stdout + "\n" + result.stderr).lowercased()

            if result.exitCode != 0 {
                if combinedLower.contains("login") || combinedLower.contains("auth") || combinedLower.contains("sign in") || combinedLower.contains("unauthenticated") {
                    return QuotaSnapshot(
                        accountId: account.id,
                        status: .needsAuth("Antigravity CLI 尚未登录或会话已过期，请在终端运行 agy 登录")
                    )
                }
                let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                let message = detail.isEmpty ? "agy usage 执行失败 (exit \(result.exitCode))" : "agy usage 失败：\(detail)"
                return QuotaSnapshot(accountId: account.id, status: .error(message))
            }

            guard let data = result.stdout.data(using: .utf8), !data.isEmpty else {
                return QuotaSnapshot(accountId: account.id, status: .error("agy usage --json 未返回数据"))
            }

            return Self.parseAgyUsageJSON(data: data, accountId: account.id)
        } catch {
            return QuotaSnapshot(
                accountId: account.id,
                status: .error("调用 agy CLI 失败：\(error.localizedDescription)")
            )
        }
    }

    private struct ProcessResult {
        let stdout: String
        let stderr: String
        let exitCode: Int32
    }

    private func runAgyUsage(binaryPath: String, timeoutSeconds: TimeInterval) async throws -> ProcessResult {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: binaryPath)
            process.arguments = ["usage", "--json"]

            var env = ProcessInfo.processInfo.environment
            let localBin = NSString(string: "~/.local/bin").expandingTildeInPath
            let extraPath = "\(localBin):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
            if let existingPath = env["PATH"], !existingPath.isEmpty {
                env["PATH"] = "\(extraPath):\(existingPath)"
            } else {
                env["PATH"] = extraPath
            }
            process.environment = env

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let lock = NSLock()
            var finished = false

            let resumeOnce: (Result<ProcessResult, Error>) -> Void = { outcome in
                lock.lock()
                defer { lock.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(with: outcome)
            }

            let timeoutWork = DispatchWorkItem {
                if process.isRunning {
                    process.terminate()
                }
                resumeOnce(.failure(NSError(
                    domain: "AntigravityProvider",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "执行超时（超过 \(Int(timeoutSeconds)) 秒）"]
                )))
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)

            process.terminationHandler = { proc in
                timeoutWork.cancel()
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let outStr = String(data: outData, encoding: .utf8) ?? ""
                let errStr = String(data: errData, encoding: .utf8) ?? ""
                resumeOnce(.success(ProcessResult(stdout: outStr, stderr: errStr, exitCode: proc.terminationStatus)))
            }

            do {
                try process.run()
            } catch {
                timeoutWork.cancel()
                resumeOnce(.failure(error))
            }
        }
    }

    public static func parseAgyUsageJSON(
        data: Data,
        accountId: UUID,
        now: Date = Date()
    ) -> QuotaSnapshot {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .error("agy usage --json 返回格式不是有效的 JSON")
            )
        }

        // Unwrap envelope: command.data -> data -> root
        let payload: [String: Any]
        if let commandObj = root["command"] as? [String: Any],
           let commandData = commandObj["data"] as? [String: Any] {
            payload = commandData
        } else if let dataObj = root["data"] as? [String: Any] {
            payload = dataObj
        } else {
            payload = root
        }

        let planLabel = firstString(in: payload, keys: ["plan_name", "planName", "plan", "tier", "subscription_tier"])
        let email = firstString(in: payload, keys: ["email", "user_email", "account_email"])
        let summaryText = firstString(in: payload, keys: ["summary", "message", "description", "quota_summary", "quotaSummary"])

        var parsedBuckets: [RawParsedBucket] = []

        if let groups = payload["groups"] as? [[String: Any]] {
            for (gIdx, group) in groups.enumerated() {
                let groupName = firstString(in: group, keys: ["display_name", "displayName", "name", "label", "id"]) ?? "group_\(gIdx)"
                let buckets = (group["buckets"] as? [[String: Any]]) ?? []
                for (bIdx, bucket) in buckets.enumerated() {
                    if let parsed = parseBucket(bucket, groupLabel: groupName, fallbackIndex: bIdx) {
                        parsedBuckets.append(parsed)
                    }
                }
            }
        }

        if parsedBuckets.isEmpty, let flatBuckets = payload["buckets"] as? [[String: Any]] {
            for (bIdx, bucket) in flatBuckets.enumerated() {
                if let parsed = parseBucket(bucket, groupLabel: nil, fallbackIndex: bIdx) {
                    parsedBuckets.append(parsed)
                }
            }
        }

        var metrics: [QuotaMetric] = []

        if !parsedBuckets.isEmpty {
            // Find the lowest remaining percentage to mark as primary
            var lowestIndex = 0
            var lowestVal = parsedBuckets[0].remainingPct
            for (idx, bucket) in parsedBuckets.enumerated() where bucket.remainingPct < lowestVal {
                lowestVal = bucket.remainingPct
                lowestIndex = idx
            }

            for (idx, bucket) in parsedBuckets.enumerated() {
                let used = max(0, min(100, 100.0 - bucket.remainingPct))
                metrics.append(
                    QuotaMetric(
                        id: bucket.id,
                        title: bucket.title,
                        isPrimary: idx == lowestIndex,
                        kind: .percentage(
                            remaining: bucket.remainingPct,
                            used: used,
                            resetAt: bucket.resetAt,
                            windowLabel: bucket.rawWindow
                        )
                    )
                )
            }
        }

        // Optional credits info
        if let credits = payload["credits"] as? [String: Any] {
            let balance = ProviderNetworkHelper.parseFlexibleDouble(credits["remaining"])
                ?? ProviderNetworkHelper.parseFlexibleDouble(credits["balance"])
                ?? ProviderNetworkHelper.parseFlexibleDouble(credits["available"])
            if let balance = balance {
                let unit = firstString(in: credits, keys: ["unit", "currency"])
                if let unit = unit, ["USD", "CNY", "EUR", "GBP", "JPY"].contains(unit.uppercased()) {
                    metrics.append(QuotaMetric(
                        id: "credits",
                        title: "AI 点数余额",
                        isPrimary: metrics.isEmpty,
                        kind: .currency(remaining: balance, used: nil, total: nil, currency: unit.uppercased(), subtitle: nil)
                    ))
                } else {
                    let formatted = balance.rounded() == balance ? "\(Int(balance))" : String(format: "%.2f", balance)
                    metrics.append(QuotaMetric(
                        id: "credits",
                        title: "AI 点数余额",
                        isPrimary: metrics.isEmpty,
                        kind: .status(label: "\(formatted) 点", detail: firstString(in: credits, keys: ["detail", "note", "label"]))
                    ))
                }
            }
        }

        // Workspace Team / PAYG informational summary without consumer 5h/weekly buckets
        if metrics.isEmpty {
            let label = planLabel ?? "已连接"
            let detail = summaryText ?? "当前账号返回汇总信息（无 5 小时 / 每周倒计时分桶）"
            return QuotaSnapshot(
                accountId: accountId,
                fetchedAt: now,
                status: .ok,
                planLabel: planLabel ?? "Antigravity",
                accountEmail: email,
                metrics: [
                    QuotaMetric(
                        id: "summary",
                        title: "配额状态",
                        isPrimary: true,
                        kind: .status(label: label, detail: detail)
                    )
                ]
            )
        }

        return QuotaSnapshot(
            accountId: accountId,
            fetchedAt: now,
            status: .ok,
            planLabel: planLabel ?? "Antigravity",
            accountEmail: email,
            metrics: metrics
        )
    }

    private struct RawParsedBucket {
        let id: String
        let title: String
        let remainingPct: Double
        let resetAt: Date?
        let rawWindow: String?
    }

    private static func parseBucket(_ bucket: [String: Any], groupLabel: String?, fallbackIndex: Int) -> RawParsedBucket? {
        guard let fraction = ProviderNetworkHelper.parseFlexibleDouble(bucket["remaining_fraction"])
                ?? ProviderNetworkHelper.parseFlexibleDouble(bucket["remainingFraction"]) else {
            return nil
        }

        let clamped = max(0.0, min(1.0, fraction))
        let remainingPct = clamped * 100.0
        let rawId = firstString(in: bucket, keys: ["id", "window", "label"]) ?? "bucket_\(fallbackIndex)"

        let resetStr = firstString(in: bucket, keys: ["reset_time", "resetTime", "resetsAt", "resets_at"])
        var resetAt: Date? = nil
        if let parsedDate = ProviderNetworkHelper.parseISO8601Date(resetStr),
           parsedDate.timeIntervalSince1970 > 1.0 {
            // Untouched 100% buckets emit 1970-01-01T00:00:00Z -> treat as nil
            resetAt = parsedDate
        }

        let groupPrefix = friendlyGroupName(groupLabel ?? rawId)
        let windowLabel = friendlyWindowName(rawId)
        let title: String
        if let groupPrefix = groupPrefix, let windowLabel = windowLabel {
            title = "\(groupPrefix) · \(windowLabel)"
        } else {
            title = windowLabel ?? groupPrefix ?? rawId
        }

        let uniqueId = groupLabel.map { "\($0)_\(rawId)" } ?? rawId
        return RawParsedBucket(
            id: uniqueId,
            title: title,
            remainingPct: remainingPct,
            resetAt: resetAt,
            rawWindow: rawId
        )
    }

    private static func friendlyGroupName(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("3p") || lower.contains("third") || lower.contains("claude") || lower.contains("gpt") {
            return "第三方模型"
        }
        if lower.contains("gemini") {
            return "Gemini"
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func friendlyWindowName(_ raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("5h") || lower.contains("5-hour") || lower.contains("five_hour") {
            return "5 小时额度"
        }
        if lower.contains("week") || lower.contains("7d") || lower.contains("7-day") {
            return "每周额度"
        }
        if lower.contains("day") || lower.contains("24h") || lower.contains("daily") {
            return "每日额度"
        }
        if lower.contains("month") || lower.contains("30d") {
            return "每月额度"
        }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func firstString(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let str = dict[key] as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }
}
