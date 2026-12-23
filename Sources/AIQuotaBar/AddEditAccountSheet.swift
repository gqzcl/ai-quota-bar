import SwiftUI
import AIQuotaCore

@MainActor
final class AddEditAccountViewModel: ObservableObject {
    @Published var name: String = ""
    @Published var provider: ProviderType = .chatgptCodex
    @Published var authMode: AuthMode = .localCLI
    @Published var apiKeyInput: String = ""
    @Published var customPath: String = ""
    @Published var monthlyBudgetString: String = ""
    @Published var pinnedInMenuBar: Bool = false

    func load(from mode: AddEditAccountSheet.Mode) {
        switch mode {
        case .add:
            name = provider.displayName
            authMode = provider.defaultAuthMode
        case .edit(let acc):
            name = acc.name
            provider = acc.provider
            authMode = acc.authMode
            customPath = acc.customCredentialPath ?? ""
            if let budget = acc.monthlyBudgetUSD {
                monthlyBudgetString = String(format: "%g", budget)
            }
            pinnedInMenuBar = acc.pinnedInMenuBar
        }
    }
}

struct AddEditAccountSheet: View {
    enum Mode {
        case add
        case edit(AccountConfig)
    }

    let mode: Mode
    @ObservedObject var controller: AppController
    @ObservedObject var vm: AddEditAccountViewModel
    @Environment(\.dismiss) private var dismiss

    init(mode: Mode, controller: AppController) {
        self.mode = mode
        self.controller = controller
        let model = AddEditAccountViewModel()
        model.load(from: mode)
        self.vm = model
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isEditing ? "编辑订阅 / API 账号" : "添加订阅 / API 账号")
                .font(.title3.bold())

            Form {
                if !isEditing {
                    Picker("服务类型", selection: $vm.provider) {
                        ForEach(ProviderType.allCases) { p in
                            Label(p.displayName, systemImage: p.symbolName).tag(p)
                        }
                    }
                    .onChange(of: vm.provider) { _, newProvider in
                        if !newProvider.supportedAuthModes.contains(vm.authMode) {
                            vm.authMode = newProvider.defaultAuthMode
                        }
                        if vm.name.isEmpty || ProviderType.allCases.map(\.displayName).contains(vm.name) {
                            vm.name = newProvider.displayName
                        }
                    }
                } else {
                    LabeledContent("服务类型", value: vm.provider.displayName)
                }

                TextField("显示名称", text: $vm.name, prompt: Text("例如：我的 ChatGPT Plus"))

                if vm.provider.supportedAuthModes.count > 1 {
                    Picker("接入方式", selection: $vm.authMode) {
                        ForEach(vm.provider.supportedAuthModes) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if vm.authMode == .localCLI {
                    if vm.provider == .antigravity {
                        TextField(
                            "agy 可执行文件路径（留空自动查找）",
                            text: $vm.customPath,
                            prompt: Text("~/.local/bin/agy")
                        )
                        Text("通过官方命令 `agy usage --json` 查询各模型分组（Gemini 与第三方模型）剩余额度。未安装时可复制安装命令到终端执行，再运行 `agy` 登录。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button("复制安装命令") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(AntigravityProvider.installCommand, forType: .string)
                        }
                        .controlSize(.small)
                    } else {
                        TextField(
                            "凭证文件路径（留空使用默认）",
                            text: $vm.customPath,
                            prompt: Text(vm.provider.defaultCredentialPath ?? "")
                        )
                        Text("只读读取本地凭证，不会修改或覆盖原文件，避免与 CLI 的 Token 刷新冲突。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                if vm.authMode == .chromeExtension {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("直接复用你 Chrome 浏览器里的登录凭证，无需重新登录 Google / ChatGPT！安装一次配套小插件即可自动同步额度到本机 127.0.0.1:48921。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("安装步骤：打开 chrome://extensions → 开启「开发者模式」→ 点击「加载已解压的扩展程序」→ 选择 chrome-extension 文件夹。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Button("打开 Chrome 插件目录") {
                                controller.revealChromeExtensionFolder()
                            }
                            .controlSize(.small)
                            Button("在 Chrome 中打开额度页") {
                                let urlStr = vm.provider == .gemini ? "https://gemini.google.com/usage" : "https://chatgpt.com"
                                if let url = URL(string: urlStr) {
                                    controller.openInChrome(url: url)
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                }

                if vm.authMode == .webLogin {
                    Text("保存后将弹出独立浏览器窗口（每个账号拥有隔离的 Cookie 存储，支持多账号同时登录）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if vm.authMode == .apiKey {
                    SecureField(
                        isEditing ? "API Key（留空保持不变）" : "API Key",
                        text: $vm.apiKeyInput,
                        prompt: Text("sk-...")
                    )
                    Text(vm.provider.apiKeyHint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    if vm.provider.supportsMonthlyBudget {
                        TextField("月度预算 (USD，可选)", text: $vm.monthlyBudgetString, prompt: Text("例如：25"))
                    }
                }

                Toggle("固定此账号数字到顶部菜单栏", isOn: $vm.pinnedInMenuBar)
            }
            .formStyle(.grouped)

            HStack {
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(isEditing ? "保存" : "添加") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(vm.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
    }

    private func save() {
        let trimmedName = vm.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = vm.customPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let budget = Double(vm.monthlyBudgetString.trimmingCharacters(in: .whitespacesAndNewlines))

        switch mode {
        case .add:
            let account = AccountConfig(
                name: trimmedName,
                provider: vm.provider,
                authMode: vm.authMode,
                pinnedInMenuBar: vm.pinnedInMenuBar,
                customCredentialPath: trimmedPath.isEmpty ? nil : trimmedPath,
                monthlyBudgetUSD: budget
            )
            controller.addAccount(account, apiKey: vm.apiKeyInput)
            if vm.authMode == .webLogin {
                controller.openWebLoginWindow(for: account)
            }
        case .edit(var existing):
            existing.name = trimmedName
            existing.authMode = vm.authMode
            existing.customCredentialPath = trimmedPath.isEmpty ? nil : trimmedPath
            existing.monthlyBudgetUSD = budget
            existing.pinnedInMenuBar = vm.pinnedInMenuBar
            controller.updateAccount(existing, apiKey: vm.apiKeyInput)
        }
        dismiss()
    }
}
