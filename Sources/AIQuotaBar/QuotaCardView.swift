import SwiftUI
import AIQuotaCore

struct QuotaCardView: View {
    let account: AccountConfig
    let snapshot: QuotaSnapshot?
    let isRefreshing: Bool
    var tokenSummary: ProviderQuickTokenSummary? = nil
    var onOpenTokenStats: (() -> Void)? = nil
    let onRefresh: () -> Void
    let onWebLogin: () -> Void
    let onOpenInChrome: () -> Void
    let onEdit: () -> Void
    let onTogglePin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            if let snapshot = snapshot {
                if !snapshot.metrics.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(snapshot.metrics) { metric in
                            metricView(metric)
                        }
                    }
                    .opacity(snapshot.status.isHealthy ? 1.0 : 0.82)
                }

                if let msg = snapshot.status.message {
                    let bannerTitle: String? = (!snapshot.metrics.isEmpty && !snapshot.status.isHealthy)
                        ? (isNeedsAuth(snapshot.status)
                            ? "需要重新授权（保留 \(QuotaFormatter.formatRelativeTime(snapshot.fetchedAt)) 的结果）"
                            : "查询失败（保留 \(QuotaFormatter.formatRelativeTime(snapshot.fetchedAt)) 的结果）")
                        : nil
                    statusBanner(status: snapshot.status, title: bannerTitle, message: msg)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("等待首次获取额度…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            if let summary = tokenSummary {
                tokenSummaryFooter(summary)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(accentColor.opacity(0.14))
                    .frame(width: 28, height: 28)
                Image(systemName: account.provider.symbolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(accentColor)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(account.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)

                    if let plan = snapshot?.planLabel, !plan.isEmpty {
                        Text(plan)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(accentColor.opacity(0.14))
                            .foregroundStyle(accentColor)
                            .clipShape(Capsule())
                    }

                    if account.pinnedInMenuBar {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange)
                            .help("已固定显示在菜单栏")
                    }
                }

                HStack(spacing: 6) {
                    Text(subtitleLine)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if isRefreshing {
                ProgressView()
                    .controlSize(.small)
                    .frame(width: 20, height: 20)
            } else {
                Menu {
                    Button("刷新此账号", action: onRefresh)
                    if account.provider == .gemini || account.provider == .chatgptCodex {
                        Button("在 Chrome 中打开", action: onOpenInChrome)
                    }
                    if account.authMode == .webLogin {
                        Button("打开内置网页登录 / 同步", action: onWebLogin)
                    }
                    Button(account.pinnedInMenuBar ? "取消固定到菜单栏" : "固定到菜单栏", action: onTogglePin)
                    Divider()
                    Button("编辑账号…", action: onEdit)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 20, height: 20)
            }
        }
    }

    private var subtitleLine: String {
        if let email = snapshot?.accountEmail, !email.isEmpty {
            return "\(email) · \(account.authMode.displayName)"
        }
        return "\(account.provider.shortName) · \(account.authMode.displayName)"
    }

    @ViewBuilder
    private func metricView(_ metric: QuotaMetric) -> some View {
        switch metric.kind {
        case .percentage(let remaining, _, let resetAt, _):
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(metric.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("剩 \(QuotaFormatter.formatPercentage(remaining))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(colorForRemaining(remaining))
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(colorForRemaining(remaining))
                            .frame(width: max(4, geo.size.width * CGFloat(max(0, min(1, remaining / 100.0)))))
                    }
                }
                .frame(height: 6)

                if let resetAt = resetAt {
                    Text(QuotaFormatter.formatResetCountdown(to: resetAt))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

        case .currency(let remaining, let used, _, let currency, let subtitle):
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(metric.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let remaining = remaining {
                        Text(QuotaFormatter.formatCurrency(remaining, currency: currency))
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                            .foregroundStyle(remaining > 0 ? Color.primary : Color.red)
                    } else if let used = used {
                        Text(QuotaFormatter.formatCurrency(used, currency: currency))
                            .font(.system(size: 18, weight: .bold).monospacedDigit())
                    }
                }
                if let subtitle = subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

        case .status(let label, let detail):
            HStack {
                Text(metric.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(label)
                    .font(.system(size: 12, weight: .semibold))
            }
            if let detail = detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func isNeedsAuth(_ status: SnapshotStatus) -> Bool {
        if case .needsAuth = status { return true }
        return false
    }

    private func statusBanner(status: SnapshotStatus, title: String? = nil, message: String) -> some View {
        let color: Color = {
            switch status {
            case .ok: return .green
            case .warning: return .orange
            case .needsAuth: return .blue
            case .error: return .red
            }
        }()

        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: isNeedsAuth(status) ? "person.badge.key" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(color)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                if let title = title {
                    Text(title)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(message)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if case .needsAuth = status {
                if account.authMode == .chromeExtension {
                    Button("在 Chrome 打开") { onOpenInChrome() }
                        .font(.system(size: 10.5, weight: .medium))
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                } else if account.authMode == .webLogin {
                    HStack(spacing: 4) {
                        Button("Chrome 打开") { onOpenInChrome() }
                            .font(.system(size: 10, weight: .medium))
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        Button("内置登录") { onWebLogin() }
                            .font(.system(size: 10, weight: .medium))
                            .buttonStyle(.borderedProminent)
                            .controlSize(.mini)
                    }
                } else if account.provider == .antigravity {
                    Button("复制安装命令") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(AntigravityProvider.installCommand, forType: .string)
                    }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                } else {
                    Button("配置") { onEdit() }
                        .font(.system(size: 10.5, weight: .medium))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            } else if case .warning = status, (account.provider == .gemini || account.provider == .chatgptCodex), (account.authMode == .webLogin || account.authMode == .chromeExtension) {
                Button("在 Chrome 打开") { onOpenInChrome() }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
            } else if case .error = status {
                Button("重试") { onRefresh() }
                    .font(.system(size: 10.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(color.opacity(0.08))
        )
    }

    private func colorForRemaining(_ remaining: Double) -> Color {
        if remaining > 50 { return .green }
        if remaining >= 20 { return .orange }
        return .red
    }

    private func tokenSummaryFooter(_ summary: ProviderQuickTokenSummary) -> some View {
        VStack(spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: "chart.bar.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Text("Tokens")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("今日 \(TokenFormatter.formatCompact(summary.todayTokens)) · 7天 \(TokenFormatter.formatCompact(summary.last7DaysTokens)) · 本月 \(TokenFormatter.formatCompact(summary.thisMonthTokens))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if let onOpenTokenStats = onOpenTokenStats {
                    Button {
                        onOpenTokenStats()
                    } label: {
                        HStack(spacing: 2) {
                            Text("详情")
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .font(.system(size: 10, weight: .medium))
                    }
                    .buttonStyle(.link)
                }
            }
        }
    }

    private var accentColor: Color {
        switch account.provider {
        case .chatgptCodex: return .teal
        case .gemini: return .blue
        case .antigravity: return .mint
        case .openRouter: return .purple
        case .deepSeek: return .indigo
        case .openAIAPI: return .green
        case .anthropicAPI: return .orange
        case .siliconFlow: return .cyan
        }
    }
}
