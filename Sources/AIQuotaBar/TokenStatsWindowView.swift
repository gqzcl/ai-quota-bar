import SwiftUI
import AIQuotaCore

// MARK: - Model Color Palette

private enum ModelColorPalette {
    static let colors: [Color] = [
        Color(red: 0.22, green: 0.56, blue: 0.96), // Blue
        Color(red: 0.13, green: 0.72, blue: 0.62), // Teal
        Color(red: 0.95, green: 0.58, blue: 0.18), // Amber
        Color(red: 0.60, green: 0.42, blue: 0.94), // Purple
        Color(red: 0.92, green: 0.36, blue: 0.48), // Rose
        Color(red: 0.25, green: 0.74, blue: 0.38), // Green
        Color(red: 0.18, green: 0.70, blue: 0.88), // Cyan
        Color(red: 0.86, green: 0.46, blue: 0.78), // Orchid
        Color(red: 0.93, green: 0.73, blue: 0.20), // Gold
        Color(red: 0.52, green: 0.58, blue: 0.68)  // Slate
    ]

    static func colorMap(for items: [ModelTokenBreakdown]) -> [String: Color] {
        var map: [String: Color] = [:]
        for (idx, item) in items.enumerated() {
            map[item.id] = colors[idx % colors.count]
        }
        return map
    }

    static func color(for id: String, in map: [String: Color]) -> Color {
        map[id] ?? Color.accentColor
    }
}

// MARK: - Standalone Token Stats Window

struct TokenStatsWindowView: View {
    @ObservedObject var controller: AppController

    var body: some View {
        let report = controller.tokenReport
        let colorMap = ModelColorPalette.colorMap(for: report.byModel)
        VStack(spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TokenFilterPanel(
                        controller: controller,
                        availableModels: report.availableModels,
                        availableHosts: report.availableHosts,
                        compact: false
                    )
                    TokenSummaryGrid(totals: report.totals, elapsedSeconds: report.elapsedSeconds, compact: false)
                    DailyTrendChartCard(
                        buckets: report.daily,
                        granularity: report.trendGranularity,
                        models: report.byModel,
                        colorMap: colorMap
                    )
                    ModelBreakdownCard(
                        items: report.byModel,
                        totalTokens: report.totals.totalTokens,
                        elapsedSeconds: report.elapsedSeconds,
                        colorMap: colorMap,
                        pricingOverrides: controller.dynamicModelPrices,
                        compact: false
                    )
                }
                .padding(16)
            }
            Divider()
            statusFooter
        }
        .frame(minWidth: 660, minHeight: 480)
    }

    private var headerBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.accentColor.opacity(0.14))
                    .frame(width: 32, height: 32)
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.tint)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("本地 Token 消耗统计")
                    .font(.title3.bold())
                Text("只读解析 Codex 与 Google Antigravity 本地日志 · 增量缓存 · 零侵入")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                Task { await controller.refreshTokenUsage() }
            } label: {
                if controller.isScanningTokens {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("扫描中…")
                    }
                } else {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
            }
            .disabled(controller.isScanningTokens)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var statusFooter: some View {
        HStack(spacing: 10) {
            Text("本机 Codex：\(controller.codexLogFileCount) · AGY：\(controller.antigravityLogFileCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(controller.remoteHosts.filter(\.isEnabled)) { host in
                let st = controller.remoteHostStatuses[host.id]
                Text("·")
                    .foregroundStyle(.tertiary)
                HStack(spacing: 4) {
                    Circle()
                        .fill((st?.isOnline ?? false) ? Color.green : (st?.lastSyncedAt != nil ? Color.orange : Color.secondary))
                        .frame(width: 6, height: 6)
                    Text((st?.isOnline ?? false)
                         ? "\(host.name) 在线"
                         : (st?.lastSyncedAt != nil ? "\(host.name) 离线(缓存)" : "\(host.name) 待同步"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("管理远端主机…") {
                controller.openManagerWindow(initialTab: .remoteHosts)
            }
            .buttonStyle(.link)
            .font(.caption)
            if let last = controller.lastTokenScanDate {
                Text("· 上次扫描：\(QuotaFormatter.formatRelativeTime(last))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }
}

// MARK: - Popover Compact Token Stats Tab

struct PopoverTokenStatsView: View {
    @ObservedObject var controller: AppController
    let onOpenFullWindow: () -> Void

    var body: some View {
        let report = controller.tokenReport
        let colorMap = ModelColorPalette.colorMap(for: report.byModel)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                TokenFilterPanel(
                    controller: controller,
                    availableModels: report.availableModels,
                    availableHosts: report.availableHosts,
                    compact: true
                )
                TokenSummaryGrid(totals: report.totals, elapsedSeconds: report.elapsedSeconds, compact: true)
                ModelBreakdownCard(
                    items: report.byModel,
                    totalTokens: report.totals.totalTokens,
                    elapsedSeconds: report.elapsedSeconds,
                    colorMap: colorMap,
                    pricingOverrides: controller.dynamicModelPrices,
                    compact: true
                )

                Button {
                    onOpenFullWindow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.right.square")
                        Text("在新窗口打开完整统计与趋势图")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(12)
        }
        .frame(maxHeight: 420)
    }
}

// MARK: - Shared Filter Panel

private struct TokenFilterPanel: View {
    @ObservedObject var controller: AppController
    let availableModels: [String]
    let availableHosts: [TokenHostOption]
    let compact: Bool

    private var selectedSourceTag: String {
        if controller.tokenFilter.sources.count == 1, let only = controller.tokenFilter.sources.first {
            return only.rawValue
        }
        return "all"
    }

    private static let quickHourPresets = [1, 3, 5, 12, 24, 48]

    private static let rangeHintFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH:mm"
        return f
    }()

    private func dateOnlyBinding(for keyPath: WritableKeyPath<TokenUsageFilter, Date>) -> Binding<Date> {
        Binding(
            get: { controller.tokenFilter[keyPath: keyPath] },
            set: { newDate in
                let cal = Calendar.current
                let oldHour = cal.component(.hour, from: controller.tokenFilter[keyPath: keyPath])
                var comps = cal.dateComponents([.year, .month, .day], from: newDate)
                comps.hour = oldHour
                comps.minute = 0
                comps.second = 0
                controller.tokenFilter[keyPath: keyPath] = cal.date(from: comps) ?? newDate
            }
        )
    }

    private func hourBinding(for keyPath: WritableKeyPath<TokenUsageFilter, Date>) -> Binding<Int> {
        Binding(
            get: { Calendar.current.component(.hour, from: controller.tokenFilter[keyPath: keyPath]) },
            set: { newHour in
                let cal = Calendar.current
                var comps = cal.dateComponents([.year, .month, .day], from: controller.tokenFilter[keyPath: keyPath])
                comps.hour = max(0, min(23, newHour))
                comps.minute = 0
                comps.second = 0
                if let updated = cal.date(from: comps) {
                    controller.tokenFilter[keyPath: keyPath] = updated
                }
            }
        )
    }

    private var customRangeSummaryText: String {
        let range = controller.tokenFilter.effectiveDateRange()
        let inclusiveEnd = range.endExclusive.addingTimeInterval(-60)
        let hours = max(1, Int(round(range.endExclusive.timeIntervalSince(range.start) / 3600.0)))
        return "查询区间：\(Self.rangeHintFormatter.string(from: range.start)) ～ \(Self.rangeHintFormatter.string(from: inclusiveEnd))（共 \(hours) 小时）"
    }

    private var recentHoursSummaryText: String {
        let now = Date()
        let range = controller.tokenFilter.effectiveDateRange(now: now)
        return "查询区间：\(Self.rangeHintFormatter.string(from: range.start)) ～ \(Self.rangeHintFormatter.string(from: now))"
    }

    private func hourDateRow(label: String, keyPath: WritableKeyPath<TokenUsageFilter, Date>) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: compact ? 11 : 12))
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
            DatePicker("", selection: dateOnlyBinding(for: keyPath), displayedComponents: .date)
                .datePickerStyle(.field)
                .labelsHidden()
                .font(.system(size: compact ? 11 : 12))
            Picker("", selection: hourBinding(for: keyPath)) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(String(format: "%02d:00", hour)).tag(hour)
                }
            }
            .labelsHidden()
            .frame(width: compact ? 74 : 78)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            // Time range + Source filter
            if compact {
                VStack(alignment: .leading, spacing: 6) {
                    timePresetPicker
                    sourcePicker
                }
            } else {
                HStack(spacing: 12) {
                    timePresetPicker
                    Spacer()
                    sourcePicker
                        .frame(maxWidth: 260)
                }
            }

            // Host / device filter pills (shown when multiple devices exist or remote host is enabled)
            if availableHosts.count > 1 || controller.remoteHosts.contains(where: \.isEnabled) {
                HStack(spacing: 6) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            modelPill(title: "全部设备", isSelected: controller.tokenFilter.selectedHosts.isEmpty) {
                                controller.tokenFilter.selectedHosts.removeAll()
                            }
                            ForEach(availableHosts) { host in
                                let selected = controller.tokenFilter.selectedHosts.contains(host.id)
                                modelPill(title: host.name, isSelected: selected) {
                                    if selected {
                                        controller.tokenFilter.selectedHosts.remove(host.id)
                                    } else {
                                        controller.tokenFilter.selectedHosts.insert(host.id)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Quick recent hours controls
            if controller.tokenFilter.preset == .recentHours {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(Self.quickHourPresets, id: \.self) { h in
                            modelPill(title: "\(h)h", isSelected: controller.tokenFilter.recentHours == h) {
                                controller.tokenFilter.recentHours = h
                            }
                        }
                        if !compact {
                            Spacer()
                            recentHoursStepper
                        }
                    }
                    if compact {
                        recentHoursStepper
                    }
                    Text(recentHoursSummaryText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            // Custom hour-level date range pickers
            if controller.tokenFilter.preset == .custom {
                VStack(alignment: .leading, spacing: 5) {
                    if compact {
                        VStack(alignment: .leading, spacing: 6) {
                            hourDateRow(label: "开始", keyPath: \.customStartDate)
                            hourDateRow(label: "结束", keyPath: \.customEndDate)
                        }
                    } else {
                        HStack(spacing: 14) {
                            hourDateRow(label: "开始", keyPath: \.customStartDate)
                            hourDateRow(label: "结束", keyPath: \.customEndDate)
                            Spacer()
                        }
                    }
                    Text(customRangeSummaryText)
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
            }

            // Custom model keyword input
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                TextField("自定义模型关键字（逗号分隔，如 neon, astra）", text: $controller.tokenFilter.customModelQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: compact ? 11 : 12))
                if !controller.tokenFilter.customModelQuery.isEmpty {
                    Button {
                        controller.tokenFilter.customModelQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
            )

            // Multi-select model pills
            if !availableModels.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(controller.tokenFilter.selectedModels.isEmpty
                             ? "模型筛选（全部 \(availableModels.count) 个）"
                             : "已选 \(controller.tokenFilter.selectedModels.count) 个模型")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if controller.tokenFilter.hasModelFilter || !controller.tokenFilter.sources.isEmpty || !controller.tokenFilter.selectedHosts.isEmpty {
                            Button("重置筛选") {
                                controller.tokenFilter.sources = []
                                controller.tokenFilter.selectedHosts = []
                                controller.tokenFilter.selectedModels = []
                                controller.tokenFilter.customModelQuery = ""
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 10.5))
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            modelPill(title: "全部模型", isSelected: controller.tokenFilter.selectedModels.isEmpty) {
                                controller.tokenFilter.selectedModels.removeAll()
                            }
                            ForEach(availableModels, id: \.self) { model in
                                let selected = controller.tokenFilter.selectedModels.contains(model)
                                modelPill(title: model, isSelected: selected) {
                                    if selected {
                                        controller.tokenFilter.selectedModels.remove(model)
                                    } else {
                                        controller.tokenFilter.selectedModels.insert(model)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(compact ? 10 : 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var recentHoursStepper: some View {
        HStack(spacing: 5) {
            Text("最近")
                .font(.system(size: compact ? 10.5 : 11.5))
                .foregroundStyle(.secondary)
            TextField(
                "",
                value: Binding(
                    get: { controller.tokenFilter.recentHours },
                    set: { controller.tokenFilter.recentHours = max(1, min(168, $0)) }
                ),
                format: .number
            )
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.center)
            .font(.system(size: compact ? 10.5 : 11.5).monospacedDigit())
            .frame(width: 44)
            Stepper(
                "",
                value: Binding(
                    get: { controller.tokenFilter.recentHours },
                    set: { controller.tokenFilter.recentHours = max(1, min(168, $0)) }
                ),
                in: 1...168
            )
            .labelsHidden()
            Text("小时")
                .font(.system(size: compact ? 10.5 : 11.5))
                .foregroundStyle(.secondary)
        }
    }

    private var timePresetPicker: some View {
        Picker("时间范围", selection: $controller.tokenFilter.preset) {
            ForEach(TokenTimeRangePreset.allCases) { preset in
                Text(preset.displayName).tag(preset)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private var sourcePicker: some View {
        Picker("来源", selection: Binding(
            get: { selectedSourceTag },
            set: { newTag in
                if newTag == "all" {
                    controller.tokenFilter.sources = []
                } else if let source = TokenSource(rawValue: newTag) {
                    controller.tokenFilter.sources = [source]
                }
            }
        )) {
            Text("全部来源").tag("all")
            Text("Codex").tag(TokenSource.codex.rawValue)
            Text("AGY").tag(TokenSource.antigravity.rawValue)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    private func modelPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 10 : 11, weight: isSelected ? .semibold : .regular))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.07))
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Summary Cards Grid

private struct TokenSummaryGrid: View {
    let totals: TokenTotals
    let elapsedSeconds: TimeInterval
    let compact: Bool

    var body: some View {
        let columns = compact
            ? [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]
            : [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ]

        let perHour = totals.tokensPerHour(over: elapsedSeconds)
        let perMinute = totals.tokensPerMinute(over: elapsedSeconds)
        let uncachedCost = totals.estimatedCostUSD + totals.cacheSavedCostUSD

        LazyVGrid(columns: columns, spacing: compact ? 8 : 10) {
            statBox(
                title: "总消耗 Token",
                value: TokenFormatter.formatCompact(totals.totalTokens),
                detail: "\(TokenFormatter.formatExact(totals.totalTokens)) · \(totals.requestCount) 次请求",
                accent: .accentColor
            )
            statBox(
                title: "折合 API 费用",
                value: totals.pricedRequestCount > 0 ? TokenFormatter.formatUSD(totals.estimatedCostUSD) : "—",
                detail: totals.unpricedRequestCount > 0
                    ? "\(totals.unpricedRequestCount) 次未定价 · 官方公开价"
                    : "按官方 API 公开价估算",
                accent: .green
            )
            statBox(
                title: "消耗速率",
                value: TokenFormatter.formatRate(perHour, unit: "h"),
                detail: "均速 \(TokenFormatter.formatRate(perMinute, unit: "m"))",
                accent: .purple
            )
            statBox(
                title: "输出速率",
                value: totals.outputTokensPerSecond.map { TokenFormatter.formatTokensPerSecond($0) } ?? "—",
                detail: {
                    if let tps = totals.outputTokensPerSecond, tps > 0 {
                        if let ttft = totals.averageTTFTMs {
                            return "平均首字 \(TokenFormatter.formatLatencyMs(ttft))"
                        }
                        return "端到端实测生成速率"
                    }
                    return "当前范围暂无耗时样本"
                }(),
                accent: .mint
            )
            statBox(
                title: "非缓存输入",
                value: TokenFormatter.formatCompact(totals.inputTokens),
                detail: totals.cacheWriteTokens > 0
                    ? "含缓存写 \(TokenFormatter.formatCompact(totals.cacheWriteTokens))"
                    : TokenFormatter.formatExact(totals.inputTokens),
                accent: .blue
            )
            statBox(
                title: "缓存读取",
                value: TokenFormatter.formatCompact(totals.cacheReadTokens),
                detail: "命中率 \(TokenFormatter.formatPercent(totals.cacheHitRate))",
                accent: .teal
            )
            statBox(
                title: "输出 Token",
                value: TokenFormatter.formatCompact(totals.outputTokens),
                detail: totals.reasoningTokens > 0
                    ? "含推理 \(TokenFormatter.formatCompact(totals.reasoningTokens))"
                    : TokenFormatter.formatExact(totals.outputTokens),
                accent: .orange
            )
            statBox(
                title: "缓存节省费用",
                value: totals.pricedRequestCount > 0 ? TokenFormatter.formatUSD(totals.cacheSavedCostUSD) : "—",
                detail: totals.pricedRequestCount > 0
                    ? "无缓存需 \(TokenFormatter.formatUSD(uncachedCost))"
                    : "暂无可计价样本",
                accent: .indigo
            )
        }
    }

    private func statBox(title: String, value: String, detail: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text(value)
                .font(.system(size: compact ? 18 : 22, weight: .bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(detail)
                .font(.system(size: compact ? 9.5 : 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(compact ? 9 : 12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - Daily Trend Bar Chart

private struct DailyTrendChartCard: View {
    let buckets: [DailyTokenBucket]
    let granularity: TrendGranularity
    let models: [ModelTokenBreakdown]
    let colorMap: [String: Color]

    private var maxTokens: Int {
        max(1, buckets.map { $0.totals.totalTokens }.max() ?? 1)
    }

    private var duplicateModelNames: Set<String> {
        var counts: [String: Int] = [:]
        for m in models {
            counts[m.model, default: 0] += 1
        }
        return Set(counts.filter { $0.value > 1 }.keys)
    }

    private static let dayLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d"
        return f
    }()

    private static let hourLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:00"
        return f
    }()

    private static let crossDayHourLabelFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M/d HH"
        return f
    }()

    private func label(for bucket: DailyTokenBucket, index: Int) -> String {
        switch granularity {
        case .daily:
            return Self.dayLabelFormatter.string(from: bucket.date)
        case .hourly:
            let hour = Calendar.current.component(.hour, from: bucket.date)
            if hour == 0 && index != 0 {
                return Self.crossDayHourLabelFormatter.string(from: bucket.date)
            }
            return Self.hourLabelFormatter.string(from: bucket.date)
        }
    }

    private func tooltipText(for bucket: DailyTokenBucket) -> String {
        var lines: [String] = [
            bucket.id,
            "总计: \(TokenFormatter.formatExact(bucket.totals.totalTokens)) (\(bucket.totals.requestCount) 次)"
                + (bucket.totals.pricedRequestCount > 0 ? " · ≈ \(TokenFormatter.formatUSD(bucket.totals.estimatedCostUSD))" : ""),
            "输入: \(TokenFormatter.formatExact(bucket.totals.inputTokens)) · 缓存读: \(TokenFormatter.formatExact(bucket.totals.cacheReadTokens)) (命中 \(TokenFormatter.formatPercent(bucket.totals.cacheHitRate))) · 输出: \(TokenFormatter.formatExact(bucket.totals.outputTokens))"
        ]
        if !bucket.byModel.isEmpty {
            lines.append("── 分模型 ──")
            let dupNames = duplicateModelNames
            for seg in bucket.byModel {
                let name = dupNames.contains(seg.model) ? "\(seg.model) (\(seg.source.shortName))" : seg.model
                lines.append("• \(name): \(TokenFormatter.formatExact(seg.tokens))")
            }
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func stackedBar(for bucket: DailyTokenBucket) -> some View {
        let total = bucket.totals.totalTokens
        if total <= 0 {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(height: 2)
        } else {
            let barHeight = max(4, 104 * CGFloat(total) / CGFloat(maxTokens))
            if bucket.byModel.isEmpty {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(Color.accentColor)
                    .frame(height: barHeight)
            } else {
                // Render highest-volume model at the bottom so layers stay visually stable across buckets
                VStack(spacing: 0) {
                    ForEach(Array(bucket.byModel.reversed())) { seg in
                        let fraction = CGFloat(seg.tokens) / CGFloat(total)
                        Rectangle()
                            .fill(ModelColorPalette.color(for: seg.id, in: colorMap))
                            .frame(height: max(0.5, barHeight * fraction))
                    }
                }
                .frame(height: barHeight)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
        }
    }

    var body: some View {
        let dupNames = duplicateModelNames
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(granularity == .hourly ? "每小时消耗趋势" : "每日消耗趋势")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("峰值 \(TokenFormatter.formatCompact(maxTokens == 1 && buckets.allSatisfy { $0.totals.totalTokens == 0 } ? 0 : maxTokens))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if !models.isEmpty && !buckets.allSatisfy({ $0.totals.totalTokens == 0 }) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(models) { item in
                            let name = dupNames.contains(item.model) ? "\(item.model) (\(item.source.shortName))" : item.model
                            HStack(spacing: 4) {
                                RoundedRectangle(cornerRadius: 2, style: .continuous)
                                    .fill(ModelColorPalette.color(for: item.id, in: colorMap))
                                    .frame(width: 8, height: 8)
                                Text(name)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            if buckets.isEmpty || buckets.allSatisfy({ $0.totals.totalTokens == 0 }) {
                Text("所选范围内暂无 Token 消耗记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 24)
            } else {
                HStack(alignment: .bottom, spacing: buckets.count > 20 ? 3 : 6) {
                    ForEach(Array(buckets.enumerated()), id: \.element.id) { idx, bucket in
                        let showLabel = shouldShowLabel(index: idx, total: buckets.count)
                        VStack(spacing: 4) {
                            Spacer(minLength: 0)
                            stackedBar(for: bucket)
                            Text(showLabel ? label(for: bucket, index: idx) : " ")
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .help(tooltipText(for: bucket))
                    }
                }
                .frame(height: 126)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func shouldShowLabel(index: Int, total: Int) -> Bool {
        if total <= 10 { return true }
        if index == 0 || index == total - 1 { return true }
        let stride = max(2, total / 7)
        return index % stride == 0
    }
}

// MARK: - Model Breakdown Table

private struct ModelBreakdownCard: View {
    let items: [ModelTokenBreakdown]
    let totalTokens: Int
    let elapsedSeconds: TimeInterval
    let colorMap: [String: Color]
    let pricingOverrides: [String: ModelPrice]
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("按模型明细")
                    .font(.system(size: compact ? 12 : 13, weight: .semibold))
                Spacer()
                Text("\(items.count) 个模型")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }

            if items.isEmpty {
                Text("没有符合当前筛选条件的 Token 记录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, compact ? 16 : 24)
            } else {
                VStack(spacing: compact ? 8 : 10) {
                    ForEach(items) { item in
                        modelRow(item)
                    }
                }
            }
        }
        .padding(compact ? 10 : 14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func modelRow(_ item: ModelTokenBreakdown) -> some View {
        let share = totalTokens > 0 ? Double(item.totals.totalTokens) / Double(totalTokens) : 0
        let barColor = ModelColorPalette.color(for: item.id, in: colorMap)
        let sourceTint: Color = item.source == .codex ? .teal : .mint

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(barColor)
                    .frame(width: 7, height: 7)

                Text(item.source.shortName)
                    .font(.system(size: 9.5, weight: .semibold))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(sourceTint.opacity(0.16))
                    .foregroundStyle(sourceTint)
                    .clipShape(Capsule())

                Text(item.model)
                    .font(.system(size: compact ? 11 : 12, weight: .medium))
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(TokenFormatter.formatCompact(item.totals.totalTokens))
                    .font(.system(size: compact ? 11 : 12, weight: .semibold).monospacedDigit())
                Text("(\(TokenFormatter.formatPercent(share)))")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)

                if item.totals.pricedRequestCount > 0 {
                    Text("≈ \(TokenFormatter.formatUSD(item.totals.estimatedCostUSD))")
                        .font(.system(size: compact ? 10 : 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.green)
                        .help(pricingTooltip(for: item))
                } else {
                    Text("未定价")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(3, geo.size.width * CGFloat(max(0, min(1, share)))))
                }
            }
            .frame(height: 5)

            HStack(spacing: compact ? 6 : 8) {
                Text("入 \(TokenFormatter.formatCompact(item.totals.inputTokens))")
                Text(compact
                     ? "缓 \(TokenFormatter.formatCompact(item.totals.cacheReadTokens)) (\(TokenFormatter.formatPercent(item.totals.cacheHitRate)))"
                     : "缓 \(TokenFormatter.formatCompact(item.totals.cacheReadTokens)) (命中 \(TokenFormatter.formatPercent(item.totals.cacheHitRate)))")
                    .foregroundStyle(.teal)
                Text("出 \(TokenFormatter.formatCompact(item.totals.outputTokens))")
                if !compact && item.totals.reasoningTokens > 0 {
                    Text("推理 \(TokenFormatter.formatCompact(item.totals.reasoningTokens))")
                }
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(TokenFormatter.formatRate(item.totals.tokensPerHour(over: elapsedSeconds), unit: "h"))
                if let tps = item.totals.outputTokensPerSecond {
                    Text(TokenFormatter.formatTokensPerSecond(tps))
                        .foregroundStyle(.mint)
                }
                Spacer()
                Text("\(item.totals.requestCount) 次请求")
            }
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private func pricingTooltip(for item: ModelTokenBreakdown) -> String {
        var lines: [String] = [
            "折合 API 费用：\(TokenFormatter.formatUSD(item.totals.estimatedCostUSD))",
            "缓存节省费用：\(TokenFormatter.formatUSD(item.totals.cacheSavedCostUSD))",
            "无缓存需：\(TokenFormatter.formatUSD(item.totals.estimatedCostUSD + item.totals.cacheSavedCostUSD))"
        ]
        if let price = ModelPricingCatalog.price(for: item.model, overrides: pricingOverrides) {
            lines.append(String(
                format: "单价 ($/1M)：入 $%.2f · 缓 $%.3f · 出 $%.2f",
                price.inputPerM, price.cacheReadPerM, price.outputPerM
            ))
            if let threshold = price.longContextThreshold, let overIn = price.overInputPerM, let overOut = price.overOutputPerM {
                lines.append(String(
                    format: "超 %dK 上下文：入 $%.2f · 缓 $%.3f · 出 $%.2f",
                    threshold / 1000, overIn, price.overCacheReadPerM ?? price.cacheReadPerM, overOut
                ))
            }
        }
        return lines.joined(separator: "\n")
    }
}
