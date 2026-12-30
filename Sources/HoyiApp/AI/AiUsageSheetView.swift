import HoyiAI
import HoyiPresentation
import SwiftUI

/// Session vs device-cumulative AI usage statistics sheet with per-profile/model breakdown
/// and an explicit non-billing disclaimer.
struct AiUsageSheetView: View {
    @Bindable var coordinator: AppAiCoordinator
    var photoWallpaper: Bool = false
    var presentedInSheet: Bool = true
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var confirmReset: Bool = false
    @State private var resetNotice: String?

    private var sortedDeviceEntries: [AiUsageEntry] {
        coordinator.deviceUsageSnapshot.entries.values.sorted { lhs, rhs in
            if lhs.lastUpdatedAtMs != rhs.lastUpdatedAtMs {
                return lhs.lastUpdatedAtMs > rhs.lastUpdatedAtMs
            }
            if lhs.profileId != rhs.profileId {
                return lhs.profileId < rhs.profileId
            }
            return lhs.modelId < rhs.modelId
        }
    }

    var body: some View {
        Group {
            if presentedInSheet {
                NavigationStack {
                    usageScrollBody
                        .navigationTitle(strings.bi("AI 用量统计", "AI Usage"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(strings.bi("完成", "Done")) {
                                    closeSheet()
                                }
                                .hoyiTouchTarget()
                                .accessibilityIdentifier("ai_usage_close_button")
                            }
                        }
                }
            } else {
                usageScrollBody
            }
        }
        .hoyiTypeBoundary()
        .task {
            await coordinator.refreshUsageSnapshot()
        }
        .confirmationDialog(
            strings.bi("重置本机累计 AI 用量？", "Reset device AI usage totals?"),
            isPresented: $confirmReset,
            titleVisibility: .visible
        ) {
            Button(strings.bi("重置统计", "Reset Usage Totals"), role: .destructive) {
                Task {
                    await coordinator.resetDeviceUsage()
                    resetNotice = strings.bi("已清零本机累计用量计数。", "Device usage counters cleared.")
                }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(strings.bi(
                "仅清除本机统计计数，不影响模型服务商账户账单或已保存对话。",
                "Clears local device counters only; provider billing and saved chats are unaffected."
            ))
        }
    }

    private var usageScrollBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if coordinator.isMockMode {
                    mockNoticeRow
                }

                if let resetNotice {
                    HoyiInlineFooterNote(text: resetNotice)
                }

                sessionUsageSection.hoyiTypeBoundary()
                deviceTotalSection.hoyiTypeBoundary()
                perProfileBreakdownSection.hoyiTypeBoundary()
                disclaimerAndResetSection.hoyiTypeBoundary()
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
        .background(theme.page)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_usage_sheet_root")
    }

    private var mockNoticeRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            Text(strings.bi(
                "Mock 沙盒用量仅记录离线模拟演示数据，与真实账户完全隔离。",
                "Mock sandbox usage tracks offline demo turns only and stays isolated from live accounts."
            ))
            .hoyiTypography(.caption)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private var sessionUsageSection: some View {
        let contextUsed = Self.formatCompactCount(Int64(coordinator.estimatedContextTokens))
        let contextCap = Self.formatCompactCount(Int64(coordinator.compactionThresholdTokens))
        return HoyiGroupedSection(
            title: strings.bi("本次会话用量", "Current Session Usage"),
            footer: strings.bi(
                "当前上下文估算：\(contextUsed) / \(contextCap) tokens（接近阈值时将自动单次无工具摘要压缩）。",
                "Estimated active context: \(contextUsed) / \(contextCap) tokens (auto-compacts cleanly near threshold)."
            ),
            photoWallpaper: photoWallpaper
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                usageMetricTile(
                    label: strings.bi("请求次数", "Requests"),
                    value: "\(coordinator.sessionRequestCount)",
                    accent: theme.ink
                )
                usageMetricTile(
                    label: strings.bi("输入 Tokens", "Input"),
                    value: Self.formatCompactCount(Int64(coordinator.sessionUsage.inputTokens)),
                    accent: theme.pressure
                )
                usageMetricTile(
                    label: strings.bi("输出 Tokens", "Output"),
                    value: Self.formatCompactCount(Int64(coordinator.sessionUsage.outputTokens)),
                    accent: theme.tokens.waterFlow.color
                )
                usageMetricTile(
                    label: strings.bi("思考 Tokens", "Reasoning"),
                    value: Self.formatCompactCount(Int64(coordinator.sessionUsage.reasoningTokens)),
                    accent: theme.temperature
                )
                usageMetricTile(
                    label: strings.bi("云端 OCR 页", "OCR Pages"),
                    value: "\(coordinator.sessionOcrPages)",
                    accent: theme.preheatAmber
                )
                usageMetricTile(
                    label: strings.bi("联网搜索", "Web Search"),
                    value: "\(coordinator.sessionWebSearches)",
                    accent: theme.success
                )
            }
        }
    }

    private var deviceTotalSection: some View {
        let snap = coordinator.deviceUsageSnapshot
        return HoyiGroupedSection(
            title: strings.bi("本机累计用量", "Device Cumulative Totals"),
            photoWallpaper: photoWallpaper
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                usageMetricTile(
                    label: strings.bi("累计请求", "Requests"),
                    value: "\(snap.totalRequests)",
                    accent: theme.ink
                )
                usageMetricTile(
                    label: strings.bi("累计输入", "Total Input"),
                    value: Self.formatCompactCount(snap.totalInputTokens),
                    accent: theme.pressure
                )
                usageMetricTile(
                    label: strings.bi("累计输出", "Total Output"),
                    value: Self.formatCompactCount(snap.totalOutputTokens),
                    accent: theme.tokens.waterFlow.color
                )
                usageMetricTile(
                    label: strings.bi("累计 OCR 页", "OCR Pages"),
                    value: "\(snap.totalOcrPages)",
                    accent: theme.preheatAmber
                )
                usageMetricTile(
                    label: strings.bi("累计搜索", "Web Search"),
                    value: "\(snap.totalWebSearches)",
                    accent: theme.success
                )
            }
        }
    }

    private var perProfileBreakdownSection: some View {
        HoyiGroupedSection(
            title: strings.bi("按服务商与模型明细", "Breakdown by Profile & Model"),
            photoWallpaper: photoWallpaper,
            spacing: 10
        ) {
            if sortedDeviceEntries.isEmpty {
                Text(strings.bi("暂无本机调用记录。", "No recorded AI requests on this device yet."))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 8) {
                    ForEach(sortedDeviceEntries, id: \.slotIdentifier) { entry in
                        AiUsageEntryRow(
                            entry: entry,
                            resolvedProfile: coordinator.profiles.first(where: { $0.id == entry.profileId }),
                            photoWallpaper: photoWallpaper
                        )
                        .hoyiTypeBoundary()
                    }
                }
            }
        }
    }

    private var disclaimerAndResetSection: some View {
        HoyiGroupedSection(
            title: strings.bi("统计口径与说明", "Disclaimer & Controls"),
            photoWallpaper: photoWallpaper
        ) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .padding(.top, 2)
                Text(strings.bi(
                    "本页面仅统计本机成功返回的本地计数，不代表任何模型服务商的正式账单、费率或扣费凭证；请以各服务商控制台实际账单为准。统计文件存放在排除备份的私有目录，不含任何提示词、回复正文或密钥。",
                    "Local counters are informational estimates only and do not represent official provider billing or invoices. Check your provider dashboard for actual charges. Counters are excluded from backups and store zero prompts, responses, or keys."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }

            Button(role: .destructive) {
                confirmReset = true
            } label: {
                Text(strings.bi("清零本机累计用量", "Reset Device Usage Counters"))
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            .disabled(sortedDeviceEntries.isEmpty)
            .accessibilityIdentifier("ai_usage_reset_button")
        }
    }

    private func usageMetricTile(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(value)
                .hoyiNumericReadout(.compactMetric, weightOverride: 700)
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func closeSheet() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    fileprivate static func formatCompactCount(_ value: Int64) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", Double(value) / 1_000_000.0)
        }
        if value >= 1_000 {
            return String(format: "%.1fk", Double(value) / 1_000.0)
        }
        return "\(value)"
    }
}

private struct AiUsageEntryRow: View {
    let entry: AiUsageEntry
    let resolvedProfile: AiProviderProfile?
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(resolvedProfile?.name ?? entry.profileId)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                if let proto = resolvedProfile?.protocolKind {
                    Text(strings.bi(proto.displayNameZh, proto.displayNameEn))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.pressure)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(theme.pressure.opacity(theme.isDark ? 0.18 : 0.10)))
                }
                Spacer(minLength: 4)
                Text("\(entry.requestCount) \(strings.bi("次", "reqs"))")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(theme.muted)
            }

            Text(entry.modelId)
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)

            HStack(spacing: 12) {
                Text("\(strings.bi("输入", "In")) \(AiUsageSheetView.formatCompactCount(entry.inputTokens))")
                    .foregroundStyle(theme.pressure)
                Text("\(strings.bi("输出", "Out")) \(AiUsageSheetView.formatCompactCount(entry.outputTokens))")
                    .foregroundStyle(theme.tokens.waterFlow.color)
                if entry.reasoningTokens > 0 {
                    Text("\(strings.bi("思考", "Think")) \(AiUsageSheetView.formatCompactCount(entry.reasoningTokens))")
                        .foregroundStyle(theme.temperature)
                }
                if entry.ocrPages > 0 {
                    Text("OCR \(entry.ocrPages)p")
                        .foregroundStyle(theme.preheatAmber)
                }
                if entry.webSearches > 0 {
                    Text("\(strings.bi("搜索", "Web")) \(entry.webSearches)")
                        .foregroundStyle(theme.success)
                }
                Spacer(minLength: 0)
            }
            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
            .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private extension AiUsageEntry {
    var slotIdentifier: String {
        "\(profileId)::\(modelId)"
    }
}
