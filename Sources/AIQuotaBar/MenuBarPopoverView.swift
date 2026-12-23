import SwiftUI
import AIQuotaCore

struct MenuBarPopoverView: View {
    @ObservedObject var controller: AppController
    let closePopover: () -> Void

    private var enabledAccounts: [AccountConfig] {
        controller.accounts.filter(\.isEnabled)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("AI 订阅额度")
                        .font(.system(size: 14, weight: .semibold))
                    if let last = controller.lastRefreshDate {
                        Text("更新于 \(QuotaFormatter.formatRelativeTime(last)) · \(enabledAccounts.count) 个启用")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("无限制添加 · 本地直连")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()

                Button {
                    Task { await controller.refreshAll() }
                } label: {
                    if controller.isRefreshingAll {
                        ProgressView().controlSize(.small).frame(width: 16, height: 16)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.borderless)
                .help("立即刷新全部")
                .disabled(controller.isRefreshingAll)

                Button {
                    closePopover()
                    controller.openTokenStatsWindow()
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                }
                .buttonStyle(.borderless)
                .help("打开 Token 消耗统计窗口")

                Button {
                    closePopover()
                    controller.openManagerWindow(openAddSheetImmediately: true)
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("添加 AI 订阅或 API")

                Button {
                    closePopover()
                    controller.openManagerWindow()
                } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help("管理与设置")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            Divider()

            Picker("", selection: $controller.selectedPopoverTab) {
                ForEach(AppController.PopoverTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if controller.selectedPopoverTab == .tokens {
                PopoverTokenStatsView(controller: controller) {
                    closePopover()
                    controller.openTokenStatsWindow()
                }
            } else if enabledAccounts.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(enabledAccounts) { account in
                            let targetSource: TokenSource? = {
                                switch account.provider {
                                case .chatgptCodex: return .codex
                                case .antigravity: return .antigravity
                                default: return nil
                                }
                            }()
                            QuotaCardView(
                                account: account,
                                snapshot: controller.snapshots[account.id],
                                isRefreshing: controller.refreshingAccountIds.contains(account.id),
                                tokenSummary: controller.quickTokenSummary(for: account.provider),
                                onOpenTokenStats: targetSource.map { source in
                                    {
                                        closePopover()
                                        controller.openTokenStatsWindow(initialSource: source)
                                    }
                                },
                                onRefresh: {
                                    Task { await controller.refreshAccount(account) }
                                },
                                onWebLogin: {
                                    closePopover()
                                    controller.openWebLoginWindow(for: account)
                                },
                                onOpenInChrome: {
                                    let urlStr = account.provider == .gemini
                                        ? "https://gemini.google.com/usage"
                                        : "https://chatgpt.com"
                                    if let url = URL(string: urlStr) {
                                        controller.openInChrome(url: url)
                                    }
                                },
                                onEdit: {
                                    closePopover()
                                    controller.openManagerWindow()
                                },
                                onTogglePin: {
                                    controller.togglePin(account)
                                }
                            )
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 420)
            }

            Divider()

            // Footer
            HStack {
                Button("管理订阅…") {
                    closePopover()
                    controller.openManagerWindow()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))

                Spacer()

                Text("每 \(controller.settings.refreshIntervalMinutes) 分钟刷新")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)

                Spacer()

                Button("退出") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 400)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "tray")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("还没有启用的 AI 订阅")
                .font(.headline)
            Text("支持同时添加多个 ChatGPT/Codex、Gemini、OpenRouter、DeepSeek、OpenAI/Anthropic API 及硅基流动账号。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 10) {
                Button("扫描本地 CLI") {
                    _ = controller.scanLocalCLIAccounts()
                }
                Button("添加订阅 / API") {
                    closePopover()
                    controller.openManagerWindow(openAddSheetImmediately: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 48)
        .frame(maxWidth: .infinity)
    }
}
