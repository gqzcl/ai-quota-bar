import Foundation

public final class AppStorage {
    public let baseDirectory: URL
    private let fileManager = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public var accountsURL: URL { baseDirectory.appendingPathComponent("accounts.json") }
    public var settingsURL: URL { baseDirectory.appendingPathComponent("settings.json") }
    public var snapshotsURL: URL { baseDirectory.appendingPathComponent("snapshots_cache.json") }
    public var secretsURL: URL { baseDirectory.appendingPathComponent("secrets.json") }
    public var tokenCacheURL: URL { baseDirectory.appendingPathComponent("token_usage_cache.json") }
    public var modelPricingCacheURL: URL { baseDirectory.appendingPathComponent("model_pricing_cache.json") }
    public var remoteHostsURL: URL { baseDirectory.appendingPathComponent("remote_hosts.json") }
    public var remoteTokenCacheURL: URL { baseDirectory.appendingPathComponent("remote_token_cache.json") }

    public init(baseDirectory: URL? = nil) {
        if let dir = baseDirectory {
            self.baseDirectory = dir
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.baseDirectory = appSupport.appendingPathComponent("AIQuotaBar", isDirectory: true)
        }

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        ensureDirectoryExists()
    }

    private func ensureDirectoryExists() {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        }
    }

    // MARK: - Accounts

    public func loadAccounts() -> [AccountConfig] {
        guard fileManager.fileExists(atPath: accountsURL.path),
              let data = try? Data(contentsOf: accountsURL),
              let accounts = try? decoder.decode([AccountConfig].self, from: data) else {
            return []
        }
        return accounts
    }

    public func saveAccounts(_ accounts: [AccountConfig]) throws {
        ensureDirectoryExists()
        let data = try encoder.encode(accounts)
        try data.write(to: accountsURL, options: .atomic)
    }

    // MARK: - Settings

    public func loadSettings() -> AppSettings {
        guard fileManager.fileExists(atPath: settingsURL.path),
              let data = try? Data(contentsOf: settingsURL),
              let settings = try? decoder.decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return settings
    }

    public func saveSettings(_ settings: AppSettings) throws {
        ensureDirectoryExists()
        let data = try encoder.encode(settings)
        try data.write(to: settingsURL, options: .atomic)
    }

    // MARK: - Remote Hosts

    public func loadRemoteHosts() -> [RemoteHostConfig] {
        guard fileManager.fileExists(atPath: remoteHostsURL.path),
              let data = try? Data(contentsOf: remoteHostsURL),
              let hosts = try? decoder.decode([RemoteHostConfig].self, from: data) else {
            return []
        }
        return hosts
    }

    public func saveRemoteHosts(_ hosts: [RemoteHostConfig]) throws {
        ensureDirectoryExists()
        let data = try encoder.encode(hosts)
        try data.write(to: remoteHostsURL, options: .atomic)
    }

    // MARK: - Snapshots Cache

    public func loadSnapshots() -> [UUID: QuotaSnapshot] {
        guard fileManager.fileExists(atPath: snapshotsURL.path),
              let data = try? Data(contentsOf: snapshotsURL),
              let raw = try? decoder.decode([String: QuotaSnapshot].self, from: data) else {
            return [:]
        }
        var result: [UUID: QuotaSnapshot] = [:]
        for (key, value) in raw {
            if let uuid = UUID(uuidString: key) {
                result[uuid] = value
            }
        }
        return result
    }

    public func saveSnapshots(_ snapshots: [UUID: QuotaSnapshot]) throws {
        ensureDirectoryExists()
        var raw: [String: QuotaSnapshot] = [:]
        for (uuid, snapshot) in snapshots {
            raw[uuid.uuidString] = snapshot
        }
        let data = try encoder.encode(raw)
        try data.write(to: snapshotsURL, options: .atomic)
    }

    // MARK: - Secrets (0o600 POSIX permissions)

    public func loadAllSecrets() -> [UUID: AccountSecret] {
        guard fileManager.fileExists(atPath: secretsURL.path),
              let data = try? Data(contentsOf: secretsURL),
              let raw = try? decoder.decode([String: AccountSecret].self, from: data) else {
            return [:]
        }
        var result: [UUID: AccountSecret] = [:]
        for (key, value) in raw {
            if let uuid = UUID(uuidString: key) {
                result[uuid] = value
            }
        }
        return result
    }

    public func secret(for accountId: UUID) -> AccountSecret? {
        loadAllSecrets()[accountId]
    }

    public func saveSecret(_ secret: AccountSecret, for accountId: UUID) throws {
        var all = loadAllSecrets()
        var updated = secret
        updated.updatedAt = Date()
        all[accountId] = updated
        try writeSecrets(all)
    }

    public func removeSecret(for accountId: UUID) throws {
        var all = loadAllSecrets()
        all.removeValue(forKey: accountId)
        try writeSecrets(all)
    }

    private func writeSecrets(_ all: [UUID: AccountSecret]) throws {
        ensureDirectoryExists()
        var raw: [String: AccountSecret] = [:]
        for (uuid, secret) in all {
            raw[uuid.uuidString] = secret
        }
        let data = try encoder.encode(raw)
        try data.write(to: secretsURL, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: secretsURL.path)
    }

    // MARK: - Local CLI Discovery

    public static func detectAvailableCLICredentials(homeDirectory: String = NSHomeDirectory()) -> [ProviderType: String] {
        let fm = FileManager.default
        var found: [ProviderType: String] = [:]

        let codexPath = (homeDirectory as NSString).appendingPathComponent(".codex/auth.json")
        if fm.fileExists(atPath: codexPath) {
            found[.chatgptCodex] = codexPath
        }

        let geminiPath = (homeDirectory as NSString).appendingPathComponent(".gemini/oauth_creds.json")
        if fm.fileExists(atPath: geminiPath) {
            found[.gemini] = geminiPath
        }

        let agyCandidates = [
            (homeDirectory as NSString).appendingPathComponent(".local/bin/agy"),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy"
        ]
        if let agyPath = agyCandidates.first(where: { fm.isExecutableFile(atPath: $0) }) {
            found[.antigravity] = agyPath
        }

        return found
    }

    public static func discoverLocalCLIAccounts(
        existing: [AccountConfig] = [],
        homeDirectory: String = NSHomeDirectory()
    ) -> [AccountConfig] {
        let detected = detectAvailableCLICredentials(homeDirectory: homeDirectory)
        var discovered: [AccountConfig] = []

        if let codexPath = detected[.chatgptCodex] {
            let alreadyExists = existing.contains {
                $0.provider == .chatgptCodex && $0.authMode == .localCLI && ($0.effectiveCredentialPath == codexPath)
            }
            if !alreadyExists {
                discovered.append(
                    AccountConfig(
                        name: "ChatGPT / Codex",
                        provider: .chatgptCodex,
                        authMode: .localCLI,
                        pinnedInMenuBar: existing.isEmpty && discovered.isEmpty,
                        notes: "自动发现本地 Codex CLI 凭证"
                    )
                )
            }
        }

        if let geminiPath = detected[.gemini] {
            let alreadyExists = existing.contains {
                $0.provider == .gemini && $0.authMode == .localCLI && ($0.effectiveCredentialPath == geminiPath)
            }
            if !alreadyExists {
                discovered.append(
                    AccountConfig(
                        name: "Gemini CLI",
                        provider: .gemini,
                        authMode: .localCLI,
                        pinnedInMenuBar: existing.isEmpty && discovered.isEmpty,
                        notes: "自动发现本地 Gemini CLI 凭证"
                    )
                )
            }
        }

        if let agyPath = detected[.antigravity] {
            let alreadyExists = existing.contains {
                $0.provider == .antigravity && $0.authMode == .localCLI && ($0.effectiveCredentialPath == agyPath)
            }
            if !alreadyExists {
                discovered.append(
                    AccountConfig(
                        name: "Google Antigravity",
                        provider: .antigravity,
                        authMode: .localCLI,
                        pinnedInMenuBar: existing.isEmpty && discovered.isEmpty,
                        customCredentialPath: agyPath,
                        notes: "自动发现本地 agy CLI"
                    )
                )
            }
        }

        return discovered
    }
}
