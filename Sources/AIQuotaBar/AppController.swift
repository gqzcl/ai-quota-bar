import AppKit
import SwiftUI
import AIQuotaCore

@MainActor
final class AppController: ObservableObject {
    enum PopoverTab: String, CaseIterable {
        case quota = "额度"
        case tokens = "Token"
    }

    enum ManagerTab: String, CaseIterable {
        case accounts = "订阅账号"
        case remoteHosts = "远端主机"
    }

    @Published var accounts: [AccountConfig] = []
    @Published var snapshots: [UUID: QuotaSnapshot] = [:]
    @Published var settings: AppSettings = AppSettings()
    @Published var selectedPopoverTab: PopoverTab = .quota
    @Published var managerSelectedTab: ManagerTab = .accounts
    @Published var isRefreshingAll: Bool = false
    @Published var refreshingAccountIds: Set<UUID> = []
    @Published var lastRefreshDate: Date?
    @Published var tokenEvents: [TokenUsageEvent] = []
    @Published var tokenFilter: TokenUsageFilter = TokenUsageFilter()
    @Published var isScanningTokens: Bool = false
    @Published var lastTokenScanDate: Date?
    @Published var codexLogFileCount: Int = 0
    @Published var antigravityLogFileCount: Int = 0
    @Published var dynamicModelPrices: [String: ModelPrice] = [:]
    @Published var remoteHosts: [RemoteHostConfig] = []
    @Published var remoteHostStatuses: [UUID: RemoteHostSyncStatus] = [:]
    @Published var isSyncingRemoteHosts: Bool = false

    private var localTokenEvents: [TokenUsageEvent] = []
    private var remoteTokenEvents: [TokenUsageEvent] = []

    let storage: AIQuotaCore.AppStorage
    let quotaService: QuotaService
    let webSessionManager: WebSessionManager

    var statusItemInfoProvider: (() -> [String: Any])?

    private var syncServer: LocalSyncServer?
    private var pendingChromeProviders: Set<ProviderType> = []
    private var refreshTimer: Timer?
    private var managerWindow: NSWindow?
    private var tokenStatsWindow: NSWindow?
    private var webLoginWindows: [UUID: NSWindow] = [:]

    init(storage: AIQuotaCore.AppStorage = AIQuotaCore.AppStorage(), quotaService: QuotaService = QuotaService()) {
        self.storage = storage
        self.quotaService = quotaService
        self.webSessionManager = WebSessionManager()

        self.settings = storage.loadSettings()
        self.accounts = storage.loadAccounts()
        self.snapshots = storage.loadSnapshots()
        self.dynamicModelPrices = ModelPricingCatalog.loadCachedPrices(from: storage.modelPricingCacheURL).prices
        self.remoteHosts = storage.loadRemoteHosts()

        let cachedRemote = RemoteTokenUsageScanner.loadCachedEvents(
            for: remoteHosts,
            cacheURL: storage.remoteTokenCacheURL
        )
        self.remoteTokenEvents = cachedRemote.events
        self.remoteHostStatuses = cachedRemote.statuses
        self.tokenEvents = cachedRemote.events

        if accounts.isEmpty {
            let discovered = AIQuotaCore.AppStorage.discoverLocalCLIAccounts(existing: [])
            if !discovered.isEmpty {
                self.accounts = discovered
                try? storage.saveAccounts(discovered)
            }
        }
    }

    func start() {
        if syncServer == nil {
            let server = LocalSyncServer(
                onSync: { [weak self] provider, payloadData in
                    guard let self = self else {
                        return (false, 0, "app_deallocated")
                    }
                    return self.handleChromeSync(provider: provider, payloadData: payloadData)
                },
                onPollPending: { [weak self] in
                    guard let self = self else { return [] }
                    let drained = self.pendingChromeProviders.map(\.rawValue)
                    self.pendingChromeProviders.removeAll()
                    return drained
                },
                onHealthInfo: { [weak self] in
                    self?.statusItemInfoProvider?() ?? [:]
                }
            )
            server.start()
            syncServer = server
        }
        scheduleTimer()
        Task {
            await refreshTokenUsage()
        }
        Task {
            await refreshModelPricing()
        }
        Task {
            await refreshAll()
        }
    }

    func stop() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        syncServer?.stop()
        syncServer = nil
    }

    var menuBarBadgeText: String? {
        guard settings.showMenuBarText else { return nil }
        let enabled = accounts.filter(\.isEnabled)
        guard !enabled.isEmpty else { return nil }

        // Prefer pinned account first
        if let pinned = enabled.first(where: \.pinnedInMenuBar),
           let snap = snapshots[pinned.id],
           let text = compactBadge(from: snap) {
            return text
        }

        // Otherwise show lowest remaining percentage among subscriptions
        var lowestPct: Double?
        for account in enabled where account.provider.isSubscription {
            guard let snap = snapshots[account.id] else { continue }
            for metric in snap.metrics {
                if case .percentage(let remaining, _, _, _) = metric.kind {
                    if lowestPct == nil || remaining < lowestPct! {
                        lowestPct = remaining
                    }
                }
            }
        }
        if let pct = lowestPct {
            return QuotaFormatter.formatPercentage(pct)
        }

        // Fallback to first currency balance
        for account in enabled {
            if let snap = snapshots[account.id], let text = compactBadge(from: snap) {
                return text
            }
        }
        return nil
    }

    private func compactBadge(from snapshot: QuotaSnapshot) -> String? {
        guard let primary = snapshot.primaryMetric else { return nil }
        switch primary.kind {
        case .percentage(let remaining, _, _, _):
            return QuotaFormatter.formatPercentage(remaining)
        case .currency(let remaining, let used, _, let currency, _):
            if let remaining = remaining {
                return QuotaFormatter.formatCurrency(remaining, currency: currency)
            } else if let used = used {
                return QuotaFormatter.formatCurrency(used, currency: currency)
            }
            return nil
        case .status:
            return nil
        }
    }

    // MARK: - Refresh

    func scheduleTimer() {
        refreshTimer?.invalidate()
        let minutes = max(1, settings.refreshIntervalMinutes)
        refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAll()
            }
        }
    }

    var tokenReport: TokenUsageReport {
        TokenUsageAggregator.buildReport(
            events: tokenEvents,
            filter: tokenFilter,
            pricingOverrides: dynamicModelPrices
        )
    }

    func refreshModelPricing() async {
        let cacheURL = storage.modelPricingCacheURL
        if let updated = await ModelPricingCatalog.refreshPricesIfNeeded(cacheURL: cacheURL), !updated.isEmpty {
            dynamicModelPrices = updated
        }
    }

    func quickTokenSummary(for provider: ProviderType) -> ProviderQuickTokenSummary? {
        let source: TokenSource?
        switch provider {
        case .chatgptCodex: source = .codex
        case .antigravity: source = .antigravity
        default: source = nil
        }
        guard let source = source else { return nil }
        return TokenUsageAggregator.quickSummary(events: tokenEvents, source: source)
    }

    private func rebuildMergedTokenEvents() {
        tokenEvents = localTokenEvents + remoteTokenEvents
    }

    func refreshTokenUsage() async {
        guard !isScanningTokens else { return }
        isScanningTokens = true
        defer { isScanningTokens = false }

        let cacheURL = storage.tokenCacheURL
        let hostsSnapshot = remoteHosts
        let remoteCacheURL = storage.remoteTokenCacheURL

        async let localTask: TokenUsageScanResult = Task.detached(priority: .utility) {
            LocalTokenUsageScanner.scan(cacheURL: cacheURL)
        }.value

        let shouldSyncRemote = hostsSnapshot.contains(where: \.isEnabled)
        if shouldSyncRemote {
            isSyncingRemoteHosts = true
        }

        async let remoteTask: (events: [TokenUsageEvent], statuses: [UUID: RemoteHostSyncStatus])? = shouldSyncRemote
            ? await Task.detached(priority: .utility) {
                await RemoteTokenUsageScanner.syncAll(hosts: hostsSnapshot, cacheURL: remoteCacheURL)
            }.value
            : nil

        let localResult = await localTask
        localTokenEvents = localResult.events
        codexLogFileCount = localResult.codexFileCount
        antigravityLogFileCount = localResult.antigravityFileCount
        lastTokenScanDate = localResult.scannedAt
        rebuildMergedTokenEvents()

        if let remoteResult = await remoteTask {
            remoteTokenEvents = remoteResult.events
            remoteHostStatuses = remoteResult.statuses
            rebuildMergedTokenEvents()
        } else if !shouldSyncRemote {
            remoteTokenEvents = []
            remoteHostStatuses = [:]
            rebuildMergedTokenEvents()
        }
        isSyncingRemoteHosts = false
    }

    // MARK: - Remote Host CRUD & Sync

    func addRemoteHost(_ host: RemoteHostConfig) {
        remoteHosts.append(host)
        try? storage.saveRemoteHosts(remoteHosts)
        if host.isEnabled {
            Task { await syncRemoteHostsOnly() }
        }
    }

    func updateRemoteHost(_ host: RemoteHostConfig) {
        guard let idx = remoteHosts.firstIndex(where: { $0.id == host.id }) else { return }
        remoteHosts[idx] = host
        try? storage.saveRemoteHosts(remoteHosts)
        if host.isEnabled {
            Task { await syncRemoteHostsOnly() }
        } else {
            remoteHostStatuses.removeValue(forKey: host.id)
            tokenFilter.selectedHosts.remove(host.hostKey)
            let cached = RemoteTokenUsageScanner.loadCachedEvents(
                for: remoteHosts,
                cacheURL: storage.remoteTokenCacheURL
            )
            remoteTokenEvents = cached.events
            remoteHostStatuses = cached.statuses
            rebuildMergedTokenEvents()
        }
    }

    func deleteRemoteHost(_ host: RemoteHostConfig) {
        remoteHosts.removeAll { $0.id == host.id }
        remoteHostStatuses.removeValue(forKey: host.id)
        tokenFilter.selectedHosts.remove(host.hostKey)
        try? storage.saveRemoteHosts(remoteHosts)
        RemoteTokenUsageScanner.removeCachedHost(hostId: host.id, cacheURL: storage.remoteTokenCacheURL)
        let cached = RemoteTokenUsageScanner.loadCachedEvents(
            for: remoteHosts,
            cacheURL: storage.remoteTokenCacheURL
        )
        remoteTokenEvents = cached.events
        remoteHostStatuses = cached.statuses
        rebuildMergedTokenEvents()
    }

    func toggleRemoteHostEnabled(_ host: RemoteHostConfig) {
        guard let idx = remoteHosts.firstIndex(where: { $0.id == host.id }) else { return }
        remoteHosts[idx].isEnabled.toggle()
        try? storage.saveRemoteHosts(remoteHosts)
        if remoteHosts[idx].isEnabled {
            Task { await syncRemoteHostsOnly() }
        } else {
            tokenFilter.selectedHosts.remove(host.hostKey)
            let cached = RemoteTokenUsageScanner.loadCachedEvents(
                for: remoteHosts,
                cacheURL: storage.remoteTokenCacheURL
            )
            remoteTokenEvents = cached.events
            remoteHostStatuses = cached.statuses
            rebuildMergedTokenEvents()
        }
    }

    func syncRemoteHostsOnly() async {
        guard !isSyncingRemoteHosts else { return }
        let hostsSnapshot = remoteHosts
        guard hostsSnapshot.contains(where: \.isEnabled) else {
            remoteTokenEvents = []
            remoteHostStatuses = [:]
            rebuildMergedTokenEvents()
            return
        }
        isSyncingRemoteHosts = true
        defer { isSyncingRemoteHosts = false }

        let remoteCacheURL = storage.remoteTokenCacheURL
        let result = await Task.detached(priority: .utility) {
            await RemoteTokenUsageScanner.syncAll(hosts: hostsSnapshot, cacheURL: remoteCacheURL)
        }.value

        remoteTokenEvents = result.events
        remoteHostStatuses = result.statuses
        rebuildMergedTokenEvents()
    }

    func testRemoteHost(_ host: RemoteHostConfig) async -> (ok: Bool, message: String) {
        await Task.detached(priority: .utility) {
            await RemoteTokenUsageScanner.testConnection(host: host)
        }.value
    }

    func refreshAll() async {
        guard !isRefreshingAll else { return }
        isRefreshingAll = true
        defer { isRefreshingAll = false }

        Task { await self.refreshTokenUsage() }

        let enabled = accounts.filter(\.isEnabled)
        refreshingAccountIds = Set(enabled.map(\.id))

        let secrets = storage.loadAllSecrets()
        var results: [UUID: QuotaSnapshot] = [:]

        for account in enabled {
            let snap = await fetchSingle(account: account, secret: secrets[account.id])
            let merged = snap.preservingPreviousMetrics(from: snapshots[account.id])
            results[account.id] = merged
            snapshots[account.id] = merged
            refreshingAccountIds.remove(account.id)
        }

        lastRefreshDate = Date()
        try? storage.saveSnapshots(snapshots)
    }

    func refreshAccount(_ account: AccountConfig) async {
        refreshingAccountIds.insert(account.id)
        defer { refreshingAccountIds.remove(account.id) }

        let secret = storage.secret(for: account.id)
        let snap = await fetchSingle(account: account, secret: secret)
        snapshots[account.id] = snap.preservingPreviousMetrics(from: snapshots[account.id])
        lastRefreshDate = Date()
        try? storage.saveSnapshots(snapshots)
    }

    private func fetchSingle(account: AccountConfig, secret: AccountSecret?) async -> QuotaSnapshot {
        if account.provider == .chatgptCodex && account.authMode == .webLogin {
            let direct = await quotaService.fetchQuota(account: account, secret: secret)
            if direct.status.isHealthy {
                return direct
            }
            // Attempt silent refresh through persistent WKWebsiteDataStore in case Cloudflare blocked URLSession
            if let silent = await webSessionManager.silentRefreshChatGPT(account: account) {
                if let token = silent.accessToken {
                    var updatedSecret = secret ?? AccountSecret()
                    updatedSecret.webAccessToken = token
                    if let accId = silent.accountId { updatedSecret.webAccountId = accId }
                    if let email = silent.email { updatedSecret.webEmail = email }
                    try? storage.saveSecret(updatedSecret, for: account.id)
                }
                return silent.snapshot
            }
            return direct
        }

        if account.authMode == .chromeExtension {
            // Queue a refresh signal for the Chrome extension background poller
            pendingChromeProviders.insert(account.provider)
            // Preserve healthy Chrome-synced snapshots across timer refreshes
            if let existing = snapshots[account.id], existing.status.isHealthy {
                return existing
            }
            return await quotaService.fetchQuota(account: account, secret: secret)
        }

        if account.provider == .gemini && account.authMode == .webLogin {
            if let silent = await webSessionManager.silentRefreshGeminiWeb(account: account), silent.snapshot.status.isHealthy {
                return silent.snapshot
            }
            if let existing = snapshots[account.id], existing.status.isHealthy,
               Date().timeIntervalSince(existing.fetchedAt) < 86400 {
                return existing
            }
            return await quotaService.fetchQuota(account: account, secret: secret)
        }

        return await quotaService.fetchQuota(account: account, secret: secret)
    }

    // MARK: - Account CRUD (unlimited accounts!)

    func addAccount(_ account: AccountConfig, apiKey: String?) {
        accounts.append(account)
        try? storage.saveAccounts(accounts)
        if let apiKey = apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try? storage.saveSecret(AccountSecret(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)), for: account.id)
        }
        Task { await refreshAccount(account) }
    }

    func updateAccount(_ account: AccountConfig, apiKey: String?) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx] = account
        try? storage.saveAccounts(accounts)
        if let apiKey = apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var existing = storage.secret(for: account.id) ?? AccountSecret()
            existing.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            try? storage.saveSecret(existing, for: account.id)
        }
        Task { await refreshAccount(account) }
    }

    func deleteAccount(_ account: AccountConfig) {
        accounts.removeAll { $0.id == account.id }
        snapshots.removeValue(forKey: account.id)
        try? storage.saveAccounts(accounts)
        try? storage.saveSnapshots(snapshots)
        try? storage.removeSecret(for: account.id)
        webLoginWindows[account.id]?.close()
        webLoginWindows.removeValue(forKey: account.id)
    }

    func togglePin(_ account: AccountConfig) {
        for idx in accounts.indices {
            if accounts[idx].id == account.id {
                accounts[idx].pinnedInMenuBar.toggle()
            } else {
                accounts[idx].pinnedInMenuBar = false
            }
        }
        try? storage.saveAccounts(accounts)
    }

    func toggleEnabled(_ account: AccountConfig) {
        guard let idx = accounts.firstIndex(where: { $0.id == account.id }) else { return }
        accounts[idx].isEnabled.toggle()
        try? storage.saveAccounts(accounts)
        if accounts[idx].isEnabled {
            Task { await refreshAccount(accounts[idx]) }
        }
    }

    func updateSettings(_ newSettings: AppSettings) {
        settings = newSettings
        try? storage.saveSettings(newSettings)
        scheduleTimer()
    }

    func scanLocalCLIAccounts() -> Int {
        let discovered = AIQuotaCore.AppStorage.discoverLocalCLIAccounts(existing: accounts)
        guard !discovered.isEmpty else { return 0 }
        accounts.append(contentsOf: discovered)
        try? storage.saveAccounts(accounts)
        Task {
            for acc in discovered {
                await refreshAccount(acc)
            }
        }
        return discovered.count
    }

    func applyWebSyncResult(account: AccountConfig, result: WebSyncResult) {
        if let token = result.accessToken {
            var secret = storage.secret(for: account.id) ?? AccountSecret()
            secret.webAccessToken = token
            if let accId = result.accountId { secret.webAccountId = accId }
            if let email = result.email { secret.webEmail = email }
            try? storage.saveSecret(secret, for: account.id)
        }
        snapshots[account.id] = result.snapshot.preservingPreviousMetrics(from: snapshots[account.id])
        lastRefreshDate = Date()
        try? storage.saveSnapshots(snapshots)
    }

    // MARK: - Chrome Browser Sync

    func handleChromeSync(provider: ProviderType, payloadData: Data) -> (ok: Bool, metricsCount: Int, message: String) {
        let enabled = accounts.filter(\.isEnabled)
        var targetAccount = enabled.first(where: { $0.provider == provider && $0.authMode == .chromeExtension })
            ?? enabled.first(where: { $0.provider == provider && $0.authMode == .webLogin })
            ?? accounts.first(where: { $0.provider == provider && $0.authMode == .chromeExtension })
            ?? accounts.first(where: { $0.provider == provider && $0.authMode == .webLogin })

        if targetAccount == nil {
            let newAccount = AccountConfig(
                name: provider == .gemini ? "Gemini Web (Chrome)" : "\(provider.shortName) (Chrome)",
                provider: provider,
                authMode: .chromeExtension,
                notes: "由 Chrome 插件自动同步创建"
            )
            accounts.append(newAccount)
            try? storage.saveAccounts(accounts)
            targetAccount = newAccount
        }

        guard let account = targetAccount else {
            return (false, 0, "未找到匹配账号")
        }

        let snapshot: QuotaSnapshot
        switch provider {
        case .gemini:
            snapshot = GeminiProvider.parseWebUsagePayload(data: payloadData, accountId: account.id)
        case .chatgptCodex:
            if let obj = (try? JSONSerialization.jsonObject(with: payloadData)) as? [String: Any],
               let usageObj = obj["usage"] as? [String: Any],
               let usageData = try? JSONSerialization.data(withJSONObject: usageObj) {
                let email = obj["email"] as? String
                snapshot = ChatGPTCodexProvider.parseWhamUsage(data: usageData, accountId: account.id, fallbackEmail: email)
                if let token = obj["accessToken"] as? String, !token.isEmpty {
                    var secret = storage.secret(for: account.id) ?? AccountSecret()
                    secret.webAccessToken = token
                    if let accId = obj["accountId"] as? String { secret.webAccountId = accId }
                    if let email = email { secret.webEmail = email }
                    try? storage.saveSecret(secret, for: account.id)
                }
            } else {
                snapshot = ChatGPTCodexProvider.parseWhamUsage(data: payloadData, accountId: account.id)
            }
        default:
            return (false, 0, "暂不支持从 Chrome 同步 \(provider.displayName)")
        }

        pendingChromeProviders.remove(provider)

        // Prevent unauthenticated WKWebView refreshes from overwriting healthy Chrome-synced data
        if snapshot.status.isHealthy,
           let idx = accounts.firstIndex(where: { $0.id == account.id }),
           accounts[idx].authMode == .webLogin {
            accounts[idx].authMode = .chromeExtension
            try? storage.saveAccounts(accounts)
        }

        let mergedSnapshot = snapshot.preservingPreviousMetrics(from: snapshots[account.id])
        snapshots[account.id] = mergedSnapshot
        lastRefreshDate = Date()
        try? storage.saveSnapshots(snapshots)

        let msg = mergedSnapshot.status.message ?? "同步成功"
        return (mergedSnapshot.status.isHealthy, mergedSnapshot.metrics.count, msg)
    }

    func openInChrome(url: URL) {
        let chromeAppURL = URL(fileURLWithPath: "/Applications/Google Chrome.app")
        if FileManager.default.fileExists(atPath: chromeAppURL.path) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: chromeAppURL, configuration: config) { _, error in
                if error != nil {
                    DispatchQueue.main.async {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func revealChromeExtensionFolder() {
        let candidates = [
            Bundle.main.resourceURL?.appendingPathComponent("chrome-extension").path ?? "",
            (FileManager.default.currentDirectoryPath as NSString).appendingPathComponent("chrome-extension")
        ]
        for path in candidates where !path.isEmpty && FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            return
        }
    }

    // MARK: - Windows

    func openManagerWindow(openAddSheetImmediately: Bool = false, initialTab: ManagerTab? = nil) {
        if let tab = initialTab {
            managerSelectedTab = tab
        }

        if let existing = managerWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if openAddSheetImmediately {
                NotificationCenter.default.post(name: .aiQuotaOpenAddSheet, object: nil)
            }
            return
        }

        let view = AccountManagerWindow(controller: self, startWithAddSheet: openAddSheetImmediately)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "AI Quota Bar · 订阅管理与设置"
        window.setContentSize(NSSize(width: 760, height: 540))
        window.minSize = NSSize(width: 680, height: 460)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = WindowCloseBridge.shared
        WindowCloseBridge.shared.register(window) { [weak self] in
            self?.managerWindow = nil
        }

        managerWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func openTokenStatsWindow(initialSource: TokenSource? = nil) {
        if let source = initialSource {
            tokenFilter.sources = [source]
        }

        if let existing = tokenStatsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if tokenEvents.isEmpty {
                Task { await refreshTokenUsage() }
            }
            return
        }

        let view = TokenStatsWindowView(controller: self)
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "AI Quota Bar · Token 消耗统计"
        window.setContentSize(NSSize(width: 780, height: 580))
        window.minSize = NSSize(width: 660, height: 480)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = WindowCloseBridge.shared
        WindowCloseBridge.shared.register(window) { [weak self] in
            self?.tokenStatsWindow = nil
        }

        tokenStatsWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if tokenEvents.isEmpty {
            Task { await refreshTokenUsage() }
        }
    }

    func openWebLoginWindow(for account: AccountConfig) {
        if let existing = webLoginWindows[account.id] {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = WebLoginWindowView(account: account, controller: self) { [weak self] in
            self?.webLoginWindows[account.id]?.close()
            self?.webLoginWindows.removeValue(forKey: account.id)
        }
        let hosting = NSHostingController(rootView: view)
        let window = NSWindow(contentViewController: hosting)
        window.title = "网页登录 · \(account.name)"
        window.setContentSize(NSSize(width: 1020, height: 720))
        window.minSize = NSSize(width: 760, height: 540)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = WindowCloseBridge.shared
        WindowCloseBridge.shared.register(window) { [weak self] in
            self?.webLoginWindows.removeValue(forKey: account.id)
        }

        webLoginWindows[account.id] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

extension Notification.Name {
    static let aiQuotaOpenAddSheet = Notification.Name("aiQuotaOpenAddSheet")
}

@MainActor
private final class WindowCloseBridge: NSObject, NSWindowDelegate {
    static let shared = WindowCloseBridge()
    private var handlers: [ObjectIdentifier: () -> Void] = [:]

    func register(_ window: NSWindow, onClose: @escaping () -> Void) {
        handlers[ObjectIdentifier(window)] = onClose
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        let key = ObjectIdentifier(window)
        if let handler = handlers.removeValue(forKey: key) {
            handler()
        }
    }
}
