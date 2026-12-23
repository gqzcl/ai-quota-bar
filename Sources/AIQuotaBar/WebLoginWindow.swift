import SwiftUI
import WebKit
import AIQuotaCore

@MainActor
final class WebLoginViewModel: ObservableObject {
    @Published var webView: WKWebView?
    @Published var statusMessage: String = "请在下方页面登录账号，登录完成后点击右上角同步按钮"
    @Published var isSyncing: Bool = false
    @Published var currentURL: URL

    init(initialURL: URL) {
        self.currentURL = initialURL
    }
}

struct WebLoginWindowView: View {
    let account: AccountConfig
    @ObservedObject var controller: AppController
    @ObservedObject var vm: WebLoginViewModel
    let onClose: () -> Void

    init(account: AccountConfig, controller: AppController, onClose: @escaping () -> Void) {
        self.account = account
        self.controller = controller
        self.onClose = onClose
        let initial = account.provider == .gemini
            ? URL(string: "https://gemini.google.com/usage")!
            : URL(string: "https://chatgpt.com")!
        self.vm = WebLoginViewModel(initialURL: initial)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: account.provider.symbolName)
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(account.name)
                            .font(.headline)
                        Text(vm.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()

                    if account.provider == .gemini {
                        Picker("", selection: $vm.currentURL) {
                            Text("用量限额").tag(URL(string: "https://gemini.google.com/usage")!)
                            Text("Gemini").tag(URL(string: "https://gemini.google.com/app")!)
                            Text("AI 点数").tag(URL(string: "https://one.google.com/ai/credits")!)
                            Text("AI Studio").tag(URL(string: "https://aistudio.google.com")!)
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 320)
                    }

                    Button("在 Chrome 打开") {
                        controller.openInChrome(url: vm.currentURL)
                    }

                    Button("清除登录态") {
                        Task {
                            await controller.webSessionManager.clearDataStore(for: account.id)
                            vm.statusMessage = "已清除该账号的独立 Cookie 与会话"
                            vm.webView?.load(URLRequest(url: vm.currentURL))
                        }
                    }

                    Button {
                        Task { await performSync() }
                    } label: {
                        HStack(spacing: 5) {
                            if vm.isSyncing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                            Text(account.provider == .gemini ? "同步网页额度" : "检测登录并同步额度")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vm.isSyncing || vm.webView == nil)
                }

                if account.provider == .gemini {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.blue)
                        Text("登录 Google 账号后打开「用量限额」页（gemini.google.com/usage），点击右上角「同步网页额度」即可抓取 5 小时 / 每周额度；后续菜单栏会自动后台刷新。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
            }
            .padding(12)
            .background(.bar)

            Divider()

            IsolatedWebViewContainer(
                accountId: account.id,
                provider: account.provider,
                url: vm.currentURL,
                manager: controller.webSessionManager,
                onCreated: { wv in
                    DispatchQueue.main.async {
                        self.vm.webView = wv
                    }
                }
            )
        }
    }

    private func performSync() async {
        guard let wv = vm.webView else { return }
        vm.isSyncing = true
        defer { vm.isSyncing = false }

        let result: WebSyncResult
        if account.provider == .gemini {
            result = await controller.webSessionManager.syncGeminiPageStatus(from: wv, account: account)
        } else {
            result = await controller.webSessionManager.syncChatGPT(from: wv, account: account)
        }

        controller.applyWebSyncResult(account: account, result: result)
        switch result.snapshot.status {
        case .ok:
            vm.statusMessage = "同步成功！菜单栏已更新"
        case .warning(let msg):
            vm.statusMessage = msg
        case .needsAuth(let msg):
            vm.statusMessage = msg
        case .error(let msg):
            vm.statusMessage = msg
        }
    }
}

private struct IsolatedWebViewContainer: NSViewRepresentable {
    let accountId: UUID
    let provider: ProviderType
    let url: URL
    let manager: WebSessionManager
    let onCreated: (WKWebView) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(initialURL: url)
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = manager.makeConfiguration(for: accountId, provider: provider)
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = WebSessionManager.safariUserAgent
        webView.allowsBackForwardNavigationGestures = true
        webView.load(URLRequest(url: url))
        onCreated(webView)
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if context.coordinator.lastLoadedURL != url {
            context.coordinator.lastLoadedURL = url
            nsView.load(URLRequest(url: url))
        }
    }

    final class Coordinator {
        var lastLoadedURL: URL
        init(initialURL: URL) {
            self.lastLoadedURL = initialURL
        }
    }
}
