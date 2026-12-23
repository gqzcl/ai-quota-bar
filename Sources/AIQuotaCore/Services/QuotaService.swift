import Foundation

public final class QuotaService: @unchecked Sendable {
    private let providers: [ProviderType: QuotaProviderClient]
    private let session: URLSession

    public init(session: URLSession = ProviderNetworkHelper.makeDefaultSession()) {
        self.session = session
        let all: [QuotaProviderClient] = [
            ChatGPTCodexProvider(),
            GeminiProvider(),
            AntigravityProvider(),
            OpenRouterProvider(),
            DeepSeekProvider(),
            OpenAIAPIProvider(),
            AnthropicAPIProvider(),
            SiliconFlowProvider()
        ]
        var map: [ProviderType: QuotaProviderClient] = [:]
        for client in all {
            map[client.providerType] = client
        }
        self.providers = map
    }

    public func fetchQuota(account: AccountConfig, secret: AccountSecret?) async -> QuotaSnapshot {
        guard let provider = providers[account.provider] else {
            return QuotaSnapshot(accountId: account.id, status: .error("不支持的服务类型：\(account.provider.displayName)"))
        }
        return await provider.fetchQuota(account: account, secret: secret, session: session)
    }

    public func fetchAll(accounts: [AccountConfig], secrets: [UUID: AccountSecret]) async -> [UUID: QuotaSnapshot] {
        let enabled = accounts.filter(\.isEnabled)
        return await withTaskGroup(of: (UUID, QuotaSnapshot).self) { group in
            for account in enabled {
                let secret = secrets[account.id]
                group.addTask {
                    let snapshot = await self.fetchQuota(account: account, secret: secret)
                    return (account.id, snapshot)
                }
            }
            var results: [UUID: QuotaSnapshot] = [:]
            for await (id, snapshot) in group {
                results[id] = snapshot
            }
            return results
        }
    }
}
