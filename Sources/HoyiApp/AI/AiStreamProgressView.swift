import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Level-2 `innerCell` collapsible progress strip displayed during an active HOYI.AI turn.
///
/// Surfaces live thinking elapsed time, read-only tool call steps (`N/15` or `N/16`),
/// 200k lossless context compaction status, and pre-write retry countdown using purely
/// natural Chinese/English copy (strictly zero internal enum names).
struct AiStreamProgressView: View {
    let preview: AiStreamPreview
    let availableToolCount: Int
    let compactionThresholdTokens: Int
    let isActive: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var isExpanded: Bool = false
    @State private var toggleHapticTick: Int = 0
    @State private var retryObservedAt: Date = Date()
    @State private var observedRetryAttempt: Int? = nil

    init(
        preview: AiStreamPreview,
        availableToolCount: Int = AiToolName.deepSeekOfficialToolNames.count,
        compactionThresholdTokens: Int = AiContextPolicy.compactionTriggerTokens,
        isActive: Bool = true
    ) {
        self.preview = preview
        self.availableToolCount = max(1, availableToolCount)
        self.compactionThresholdTokens = max(1_024, compactionThresholdTokens)
        self.isActive = isActive
    }

    private var hasExpandableDetails: Bool {
        !preview.reasoningText.isEmpty
            || !preview.toolSteps.isEmpty
            || preview.estimatedContextTokens > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isActive {
                TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
                    headerButton(now: timeline.date)
                }
            } else {
                headerButton(now: Date())
            }

            if isExpanded && hasExpandableDetails {
                HoyiHairlineDivider()
                    .padding(.horizontal, 12)
                expandedDetailsSection
                    .hoyiTypeBoundary()
            }
        }
        .hoyiSurface(.innerCell)
        .hoyiHaptic(.selection, trigger: toggleHapticTick)
        .onChange(of: preview.retryAttempt) { _, newAttempt in
            if newAttempt != observedRetryAttempt {
                observedRetryAttempt = newAttempt
                retryObservedAt = Date()
            }
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Collapsible Header Row (>= 48pt hit height)

    private func headerButton(now: Date) -> some View {
        Button {
            guard hasExpandableDetails else { return }
            toggleHapticTick &+= 1
            withAnimation(HoyiMotion.quickFade) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 10) {
                leadingStatusIndicator

                VStack(alignment: .leading, spacing: 2) {
                    Text(primaryStatusCopy(now: now))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    if let secondary = secondaryMetricsCopy(now: now) {
                        Text(secondary)
                            .hoyiNumericReadout(.caption, weightOverride: 400, rounded: false)
                            .foregroundStyle(theme.muted)
                    }
                }

                Spacer(minLength: 6)

                if hasExpandableDetails {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            .contentShape(Rectangle())
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
        .disabled(!hasExpandableDetails)
    }

    @ViewBuilder
    private var leadingStatusIndicator: some View {
        if preview.isCompacting || preview.phase == .compacting {
            ProgressView()
                .controlSize(.small)
                .tint(theme.preheatAmber)
        } else if preview.phase == .retrying {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)
        } else if isActive && preview.phase != .completed && preview.phase != .failed {
            ProgressView()
                .controlSize(.small)
                .tint(theme.pressure)
        } else if preview.phase == .failed {
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.alarm)
        } else {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.success)
        }
    }

    // MARK: - Expanded Details

    private var expandedDetailsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            if preview.isCompacting || preview.estimatedContextTokens > 0 {
                compactionBudgetBar
            }

            if !preview.toolSteps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("只读工具查阅记录（不直写 · 不控机）", "Read-Only Tool Steps (Zero Write / Zero Control)"))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.muted)

                    ForEach(preview.toolSteps) { step in
                        HStack(spacing: 8) {
                            Image(systemName: stepIconName(step))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(stepIconColor(step))
                                .frame(width: 16)

                            Text(stepDisplayText(step))
                                .hoyiTypography(.caption)
                                .foregroundStyle(step.isGuarded ? theme.muted : theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if !preview.reasoningText.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("思考过程摘要", "Reasoning Notes"))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.muted)

                    ScrollView(.vertical, showsIndicators: true) {
                        Text(preview.reasoningText)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 160)
                }
            }
        }
        .padding(12)
    }

    private var compactionBudgetBar: some View {
        let ratio = min(
            1.0,
            max(0.0, Double(preview.estimatedContextTokens) / Double(max(1, compactionThresholdTokens)))
        )
        let currentK = Self.formatTokenCount(preview.estimatedContextTokens)
        let limitK = Self.formatTokenCount(compactionThresholdTokens)

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(
                    preview.isCompacting
                        ? strings.bi("正在无损整理对话上下文…", "Compacting conversation context…")
                        : strings.bi("上下文预算", "Context Budget")
                )
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)

                Spacer(minLength: 8)

                Text("\(currentK) / \(limitK)")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(ratio >= 0.85 ? theme.preheatAmber : theme.muted)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.border.opacity(0.45))
                    Capsule(style: .continuous)
                        .fill(ratio >= 0.85 ? theme.preheatAmber : theme.pressure)
                        .frame(width: max(4, geo.size.width * ratio))
                }
            }
            .frame(height: 5)
        }
    }

    // MARK: - Natural-Language Copy Builders (Zero Internal Enum Jargon)

    private func primaryStatusCopy(now: Date) -> String {
        if preview.isCompacting || preview.phase == .compacting {
            return strings.bi(
                "对话较长，正在自动整理上下文摘要（原记录完整保留）…",
                "Compacting longer conversation context while preserving full history…"
            )
        }
        if preview.phase == .retrying {
            let attempt = max(1, min(AiChatPolicy.maxPreWriteRetries, preview.retryAttempt ?? 1))
            let remainingSec = retryCountdownSeconds(attempt: attempt, now: now)
            return strings.bi(
                "连接暂未建立，准备第 \(attempt)/\(AiChatPolicy.maxPreWriteRetries) 次重试（约 \(remainingSec)s）…",
                "Connection not yet established. Retrying (\(attempt)/\(AiChatPolicy.maxPreWriteRetries) in ~\(remainingSec)s)…"
            )
        }
        switch preview.phase {
        case .idle:
            return strings.bi("准备响应…", "Preparing response…")
        case .compacting:
            return strings.bi("正在整理上下文摘要…", "Compacting context…")
        case .thinking:
            return strings.bi("正在深度思考…", "Thinking…")
        case .runningTool:
            if let lastTool = preview.toolSteps.last {
                let label = AiToolDisplayNames.localized(lastTool.toolName, zh: strings.language == .chinese)
                return strings.bi("正在\(label)…", "\(label)…")
            }
            return strings.bi("正在查阅咖啡机与豆仓只读数据…", "Checking read-only coffee data…")
        case .answering:
            return strings.bi("正在整理回答…", "Writing response…")
        case .retrying:
            return strings.bi("正在重新建立连接…", "Reconnecting…")
        case .completed:
            return strings.bi("已完成思考与只读数据查阅", "Completed reasoning and read-only checks")
        case .failed:
            return strings.bi("本轮处理未完成", "Turn did not complete")
        }
    }

    private func secondaryMetricsCopy(now: Date) -> String? {
        var parts: [String] = []

        if preview.startedAtMs > 0 {
            let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
            let elapsedSeconds = max(0.0, Double(nowMs - preview.startedAtMs) / 1_000.0)
            let formatted = elapsedSeconds < 10
                ? String(format: "%.1fs", elapsedSeconds)
                : "\(Int(elapsedSeconds.rounded()))s"
            parts.append(strings.bi("耗时 \(formatted)", "Elapsed \(formatted)"))
        }

        if preview.toolCallsUsed > 0 || !preview.toolSteps.isEmpty {
            let count = max(preview.toolCallsUsed, preview.toolSteps.count)
            if let maxTools = preview.maxToolCalls, maxTools > 0 {
                parts.append(
                    strings.bi(
                        "只读工具 \(count)/\(maxTools)",
                        "Read-only tools \(count)/\(maxTools)"
                    )
                )
            } else {
                parts.append(
                    strings.bi(
                        "已查阅 \(count) 次数据",
                        "Read-only tools \(count)"
                    )
                )
            }
        }

        if preview.webSearchesUsed > 0 {
            if let maxWeb = preview.maxWebSearches, maxWeb > 0 {
                parts.append(
                    strings.bi(
                        "联网参考 \(preview.webSearchesUsed)/\(maxWeb)",
                        "Web search \(preview.webSearchesUsed)/\(maxWeb)"
                    )
                )
            } else {
                parts.append(
                    strings.bi(
                        "联网参考 \(preview.webSearchesUsed) 次",
                        "Web searches \(preview.webSearchesUsed)"
                    )
                )
            }
        }

        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " · ")
    }

    private func retryCountdownSeconds(attempt: Int, now: Date) -> Int {
        let delays = AiChatPolicy.preWriteRetryDelaysSeconds
        let idx = max(0, min(delays.count - 1, attempt - 1))
        let total = delays[idx]
        let elapsed = max(0, now.timeIntervalSince(retryObservedAt))
        return max(1, Int(ceil(total - elapsed)))
    }

    private func stepDisplayText(_ step: AiToolStepPreview) -> String {
        let base = "\(step.stepIndex). \(AiToolDisplayNames.localized(step.toolName, zh: strings.language == .chinese))"
        guard step.isGuarded else { return base }
        return base + strings.bi("（已复用本轮查询）", " (reused in-turn data)")
    }

    private func stepIconName(_ step: AiToolStepPreview) -> String {
        if step.isError { return "exclamationmark.triangle.fill" }
        if step.isGuarded { return "arrow.uturn.left.circle.fill" }
        if step.isFinished { return "checkmark.circle.fill" }
        return "circle.dotted"
    }

    private func stepIconColor(_ step: AiToolStepPreview) -> Color {
        if step.isError { return theme.preheatAmber }
        if step.isGuarded { return theme.muted }
        if step.isFinished { return theme.success }
        return theme.pressure
    }

    private static func formatTokenCount(_ count: Int) -> String {
        if count >= 1_000 {
            let k = Double(count) / 1_000.0
            return k >= 100 ? "\(Int(k.rounded()))k" : String(format: "%.1fk", k)
        }
        return "\(count)"
    }
}

// MARK: - Compact Zero-Shift Entry Indicator for Background HOYI.AI Turns

/// Fixed-slot icon reflecting background HOYI.AI execution (`running` / `unreadCompleted` / `unreadFailed`)
/// with strict `0pt` layout shift across Home, Curves, Beans, and Extraction entry buttons.
struct AiEntryStatusIconView: View {
    let state: AiBackgroundActivityState
    var iconSize: CGFloat = 13
    var slotSize: CGFloat = 16
    var fallbackDotColor: Color? = nil
    var dotAccessibilityId: String? = nil

    @Environment(\.hoyiTheme) private var theme

    private var badgeDotColor: Color? {
        switch state {
        case .unreadCompleted:
            return theme.success
        case .unreadFailed:
            return theme.preheatAmber
        case .idle, .running:
            return fallbackDotColor
        }
    }

    var body: some View {
        ZStack {
            if state == .running {
                ProgressView()
                    .controlSize(.mini)
                    .tint(theme.pressure)
                    .accessibilityIdentifier("ai_bg_running_indicator")
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: iconSize, weight: .semibold))
            }
        }
        .frame(width: slotSize, height: slotSize)
        .overlay(alignment: .topTrailing) {
            if state != .running, let dotColor = badgeDotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .offset(x: 2, y: -2)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier(dotAccessibilityId ?? "ai_bg_unread_dot")
            }
        }
    }
}

// MARK: - Human-Readable Tool Name Mapping

enum AiToolDisplayNames {
    static func localized(_ rawName: String, zh: Bool) -> String {
        switch rawName {
        case AiToolName.currentStatus.rawValue:
            return zh ? "读取咖啡机与电子秤当前状态" : "Inspect machine & scale status"
        case AiToolName.machineContext.rawValue:
            return zh ? "读取锅炉设定与机身参数" : "Inspect machine settings"
        case AiToolName.curves.rawValue:
            return zh ? "检索曲线库" : "Search curve library"
        case AiToolName.customCurveDocument.rawValue:
            return zh ? "读取曲线阶段明细" : "Read curve stage details"
        case AiToolName.presentCurveCards.rawValue:
            return zh ? "整理推荐曲线对比卡" : "Prepare curve recommendation cards"
        case AiToolName.beanInventory.rawValue:
            return zh ? "查看豆仓库存与养豆状态" : "Inspect bean cellar inventory"
        case AiToolName.beanDetail.rawValue:
            return zh ? "查看单支豆档案与冲煮记录" : "Inspect bean profile details"
        case AiToolName.curveSequences.rawValue:
            return zh ? "查阅手冲序列列表" : "Browse pour-over sequences"
        case AiToolName.curveSequenceDocument.rawValue:
            return zh ? "读取手冲序列分段明细" : "Read sequence stage details"
        case AiToolName.extractionHistory.rawValue:
            return zh ? "查阅历史萃取记录" : "Review extraction history"
        case AiToolName.extractionSamples.rawValue:
            return zh ? "分析单杯采样曲线数据" : "Analyze shot sample curve"
        case AiToolName.shotReviewDossier.rawValue:
            return zh ? "读取单杯完整档案" : "Loading shot review dossier"
        case AiToolName.proposeCustomCurve.rawValue:
            return zh ? "起草自定义曲线方案（待手动确认）" : "Draft custom curve proposal"
        case AiToolName.proposeBeanEntry.rawValue:
            return zh ? "起草豆仓记录方案（待手动确认）" : "Draft bean record proposal"
        case AiToolName.proposeCurveSequence.rawValue:
            return zh ? "起草手冲序列方案（待手动确认）" : "Draft sequence proposal"
        case AiToolName.proposeBrewReview.rawValue:
            return zh ? "起草品鉴复盘方案（待手动确认）" : "Draft tasting review proposal"
        case AiToolName.webSearch.rawValue:
            return zh ? "联网检索公开参考资料" : "Search public web references"
        default:
            return zh ? "查阅只读资料" : "Inspect read-only data"
        }
    }
}
