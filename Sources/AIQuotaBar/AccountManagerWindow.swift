import SwiftUI
import AIQuotaCore

@MainActor
final class AccountManagerViewModel: ObservableObject {
    @Published var showingAddSheet: Bool
    @Published var editingAccount: AccountConfig?
    @Published var scanBanner: String?
    @Published var showingAddRemoteHostSheet: Bool = false
    @Published var editingRemoteHost: RemoteHostConfig?
    @Published var testingRemoteHostId: UUID?
    @Published var remoteBanner: String?
    @Published var remoteBannerOK: Bool = true

    init(startWithAddSheet: Bool = false) {
        self.showingAddSheet = startWithAddSheet
    }
}

struct AccountManagerWindow: View {
    @ObservedObject var controller: AppController
    @ObservedObject var vm: AccountManagerViewModel

    init(controller: AppController, startWithAddSheet: Bool = false) {
        self.controller = controller
        self.vm = AccountManagerViewModel(startWithAddSheet: startWithAddSheet)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(controller.managerSelectedTab == .accounts ? "订阅账号与 API 管理" : "远端主机 Token 同步")
                        .font(.title3.bold())
                    Text(controller.managerSelectedTab == .accounts
                         ? "支持无限制添加账号 · 所有 Key 与会话均仅保存在本机"
                         : "通过 SSH 免密只读汇总局域网/远端设备的 Codex 与 AGY 消耗")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                if controller.managerSelectedTab == .accounts {
                    Button {
                        controller.revealChromeExtensionFolder()
                    } label: {
                        Label("Chrome 插件目录", systemImage: "puzzlepiece.extension")
                    }

                    Button {
                        let count = controller.scanLocalCLIAccounts()
                        vm.scanBanner = count > 0
                            ? "已自动发现并导入 \(count) 个本地 CLI 凭证"
                            : "未发现新的本地 CLI 凭证（已检查 ~/.codex/auth.json、~/.gemini/oauth_creds.json 与 ~/.local/bin/agy）"
                    } label: {
                        Label("扫描本地 CLI", systemImage: "magnifyingglass")
                    }

                    Button {
                        vm.showingAddSheet = true
                    } label: {
                        Label("添加订阅 / API", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button {
                        Task { await controller.syncRemoteHostsOnly() }
                    } label: {
                        if controller.isSyncingRemoteHosts {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.small)
                                Text("同步中…")
                            }
                        } else {
                            Label("立即同步全部", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(controller.isSyncingRemoteHosts || controller.remoteHosts.isEmpty)

                    Button {
                        vm.showingAddRemoteHostSheet = true
                    } label: {
                        Label("添加远端主机", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)

            Picker("", selection: $controller.managerSelectedTab) {
                Text("订阅账号 (\(controller.accounts.count))").tag(AppController.ManagerTab.accounts)
                Text("远端主机 (\(controller.remoteHosts.count))").tag(AppController.ManagerTab.remoteHosts)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            if controller.managerSelectedTab == .accounts, let banner = vm.scanBanner {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundStyle(.blue)
                    Text(banner).font(.caption)
                    Spacer()
                    Button("关闭") { vm.scanBanner = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.blue.opacity(0.08))
            }

            if controller.managerSelectedTab == .remoteHosts, let banner = vm.remoteBanner {
                HStack(spacing: 8) {
                    Image(systemName: vm.remoteBannerOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(vm.remoteBannerOK ? .green : .orange)
                    Text(banner).font(.caption)
                    Spacer()
                    Button("关闭") { vm.remoteBanner = nil }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background((vm.remoteBannerOK ? Color.green : Color.orange).opacity(0.08))
            }

            Divider()

            if controller.managerSelectedTab == .accounts {
                // Account list
                if controller.accounts.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "plus.square.on.square")
                            .font(.system(size: 36))
                            .foregroundStyle(.secondary)
                        Text("暂无订阅账号")
                            .font(.headline)
                        Text("点击右上角「添加订阅 / API」或「扫描本地 CLI」开始使用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(controller.accounts) { account in
                            accountRow(account)
                        }
                    }
                    .listStyle(.inset(alternatesRowBackgrounds: true))
                }
            } else {
                remoteHostsListView
            }

            Divider()

            // Settings footer
            HStack(spacing: 18) {
                HStack(spacing: 6) {
                    Text("自动刷新间隔")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("", selection: Binding(
                        get: { controller.settings.refreshIntervalMinutes },
                        set: { newVal in
                            var s = controller.settings
                            s.refreshIntervalMinutes = newVal
                            controller.updateSettings(s)
                        }
                    )) {
                        Text("1 分钟").tag(1)
                        Text("3 分钟").tag(3)
                        Text("5 分钟").tag(5)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("60 分钟").tag(60)
                    }
                    .frame(width: 96)
                }

                Toggle("菜单栏显示实时数字", isOn: Binding(
                    get: { controller.settings.showMenuBarText },
                    set: { newVal in
                        var s = controller.settings
                        s.showMenuBarText = newVal
                        controller.updateSettings(s)
                    }
                ))
                .font(.caption)

                Spacer()

                Button {
                    Task { await controller.refreshAll() }
                } label: {
                    Label("立即刷新全部", systemImage: "arrow.clockwise")
                }
            }
            .padding(14)
            .background(.bar)
        }
        .sheet(isPresented: $vm.showingAddSheet) {
            AddEditAccountSheet(mode: .add, controller: controller)
        }
        .sheet(item: $vm.editingAccount) { acc in
            AddEditAccountSheet(mode: .edit(acc), controller: controller)
        }
        .sheet(isPresented: $vm.showingAddRemoteHostSheet) {
            AddEditRemoteHostSheet(mode: .add, controller: controller)
        }
        .sheet(item: $vm.editingRemoteHost) { host in
            AddEditRemoteHostSheet(mode: .edit(host), controller: controller)
        }
        .onReceive(NotificationCenter.default.publisher(for: .aiQuotaOpenAddSheet)) { _ in
            controller.managerSelectedTab = .accounts
            vm.showingAddSheet = true
        }
    }

    @ViewBuilder
    private var remoteHostsListView: some View {
        if controller.remoteHosts.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "desktopcomputer.and.arrow.down")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("暂无远端主机")
                    .font(.headline)
                Text("添加局域网或 Tailscale 上的 Linux/macOS 主机后，将通过 SSH 只读同步其 Codex 与 AGY Token 消耗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                Button("添加远端主机") {
                    vm.showingAddRemoteHostSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(controller.remoteHosts) { host in
                    remoteHostRow(host)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
    }

    private func remoteHostRow(_ host: RemoteHostConfig) -> some View {
        let status = controller.remoteHostStatuses[host.id]
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { host.isEnabled },
                set: { _ in controller.toggleRemoteHostEnabled(host) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: "server.rack")
                .font(.system(size: 16))
                .foregroundStyle(.tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(host.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(host.port == 22 ? host.sshTarget : "\(host.sshTarget):\(host.port)")
                        .font(.system(size: 10.5).monospaced())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06))
                        .clipShape(Capsule())
                }
                HStack(spacing: 8) {
                    if !host.isEnabled {
                        Text("● 已停用").font(.caption2).foregroundStyle(.secondary)
                    } else if let status = status {
                        if status.isOnline {
                            Text("● 在线").font(.caption2).foregroundStyle(.green)
                        } else if status.lastSyncedAt != nil {
                            Text("● 离线（使用缓存）").font(.caption2).foregroundStyle(.orange)
                        } else {
                            Text("● \(status.errorMessage ?? "尚未同步")").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if status.codexFileCount > 0 || status.antigravityFileCount > 0 {
                            Text("Codex \(status.codexFileCount) · AGY \(status.antigravityFileCount) 文件")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if let synced = status.lastSyncedAt {
                            Text("更新于 \(QuotaFormatter.formatRelativeTime(synced))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        Text("● 等待同步").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            Button {
                vm.testingRemoteHostId = host.id
                Task {
                    let res = await controller.testRemoteHost(host)
                    vm.remoteBannerOK = res.ok
                    vm.remoteBanner = "[\(host.name)] \(res.message)"
                    vm.testingRemoteHostId = nil
                }
            } label: {
                if vm.testingRemoteHostId == host.id {
                    ProgressView().controlSize(.mini).frame(width: 24)
                } else {
                    Text("测试")
                }
            }
            .controlSize(.small)
            .disabled(vm.testingRemoteHostId == host.id)

            Button("同步") {
                Task { await controller.syncRemoteHostsOnly() }
            }
            .controlSize(.small)
            .disabled(!host.isEnabled || controller.isSyncingRemoteHosts)

            Button("编辑") {
                vm.editingRemoteHost = host
            }
            .controlSize(.small)

            Button(role: .destructive) {
                controller.deleteRemoteHost(host)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("删除远端主机")
        }
        .padding(.vertical, 4)
    }

    private func accountRow(_ account: AccountConfig) -> some View {
        let snap = controller.snapshots[account.id]
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { account.isEnabled },
                set: { _ in controller.toggleEnabled(account) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Image(systemName: account.provider.symbolName)
                .font(.system(size: 16))
                .foregroundStyle(.tint)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.name)
                        .font(.system(size: 13, weight: .semibold))
                    Text(account.provider.shortName)
                        .font(.system(size: 10))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07))
                        .clipShape(Capsule())
                    if account.pinnedInMenuBar {
                        Label("已固定", systemImage: "pin.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(account.authMode.displayName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let status = snap?.status {
                        switch status {
                        case .ok:
                            Text("● 正常").font(.caption2).foregroundStyle(.green)
                        case .warning(let m):
                            Text("● \(m)").font(.caption2).foregroundStyle(.orange).lineLimit(1)
                        case .needsAuth(let m):
                            Text("● \(m)").font(.caption2).foregroundStyle(.blue).lineLimit(1)
                        case .error(let m):
                            Text("● \(m)").font(.caption2).foregroundStyle(.red).lineLimit(1)
                        }
                    }
                }
            }

            Spacer()

            if account.authMode == .chromeExtension {
                Button("在 Chrome 打开") {
                    let urlStr = account.provider == .gemini ? "https://gemini.google.com/usage" : "https://chatgpt.com"
                    if let url = URL(string: urlStr) {
                        controller.openInChrome(url: url)
                    }
                }
                .controlSize(.small)
            } else if account.authMode == .webLogin {
                Button("在 Chrome 打开") {
                    let urlStr = account.provider == .gemini ? "https://gemini.google.com/usage" : "https://chatgpt.com"
                    if let url = URL(string: urlStr) {
                        controller.openInChrome(url: url)
                    }
                }
                .controlSize(.small)

                Button("内置登录") {
                    controller.openWebLoginWindow(for: account)
                }
                .controlSize(.small)
            }

            Button {
                controller.togglePin(account)
            } label: {
                Image(systemName: account.pinnedInMenuBar ? "pin.fill" : "pin")
                    .foregroundStyle(account.pinnedInMenuBar ? .orange : .secondary)
            }
            .buttonStyle(.borderless)
            .help(account.pinnedInMenuBar ? "取消固定到菜单栏" : "固定到菜单栏")

            Button("测试") {
                Task { await controller.refreshAccount(account) }
            }
            .controlSize(.small)

            Button("编辑") {
                vm.editingAccount = account
            }
            .controlSize(.small)

            Button(role: .destructive) {
                controller.deleteAccount(account)
            } label: {
                Image(systemName: "trash")
                    .foregroundStyle(.red)
            }
            .buttonStyle(.borderless)
            .help("删除账号")
        }
        .padding(.vertical, 4)
    }
}
