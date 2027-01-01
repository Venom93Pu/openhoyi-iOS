import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Transcript card for an AI custom-curve draft proposal (`DomainCustomCurveProposal`).
///
/// Reuses the single unified smooth `CustomCurveSparklineView` / `CurveStageSparklineView`
/// (pressure blue, follow dashed, flow cyan/teal, bloom dashed baseline, C¹ gradient bridges)
/// and renders full 1–20 stage summaries & `AiCurveRecipeChanges` diffs for Schema 4 drafts.
struct AiCurveProposalCardView: View {
    let item: AiDisplayedCurveProposal
    var photoWallpaper: Bool = false
    let onOpenInEditor: () -> Void
    var onDismissProposal: (() -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isZh: Bool {
        strings.language == .chinese
    }

    private var doc: CustomCurveDocument {
        item.proposal.after
    }

    private var operationTitle: String {
        switch item.proposal.operation {
        case .create:
            return doc.isAdvancedMode
                ? strings.bi("新建高级曲线草稿", "New Advanced Profile Draft")
                : strings.bi("新建自定义曲线草稿", "New Custom Curve Draft")
        case .replace:
            return doc.isAdvancedMode
                ? strings.bi("修改高级曲线草稿", "Update Advanced Profile Draft")
                : strings.bi("修改自定义曲线草稿", "Update Custom Curve Draft")
        case .copyFromFactory:
            if item.proposal.factorySourceTag == "advanced-preset"
                || (item.proposal.factorySourceId.map(AdvancedCurveProfile.isPresetId) ?? false) {
                return strings.bi("基于高级预设派生草稿", "Copy from Advanced Preset Draft")
            }
            return strings.bi("基于工厂曲线派生草稿", "Copy from Factory Curve Draft")
        case .transcribeScreenshot:
            return strings.bi("识图提取曲线草稿", "Transcribed Curve Draft")
        }
    }

    private var waterMl: Int {
        if let adv = doc.advancedProfile {
            return adv.totalSafetyWaterBudgetMl
        }
        return doc.totalWaterLimitMl ?? (doc.assignedWaterTenthsMl / 10)
    }

    private var stageCount: Int {
        doc.advancedProfile?.stages.count ?? doc.stages.count
    }

    private var effectiveTargetWeightHg: Int {
        doc.advancedProfile?.finalTargetWeightHundredthsGram ?? doc.targetHundredthsGram
    }

    private var controlModeLabel: String {
        if let adv = doc.advancedProfile {
            return CurveLibraryFilterPolicy.controlModeLabel(for: adv, language: strings.language)
        }
        if doc.controlMode == .flow {
            return strings.bi("变流控制", "Flow Control")
        }
        return doc.configuration != nil
            ? strings.bi("进阶压力", "Advanced Pressure")
            : strings.bi("经典压力", "Classic Pressure")
    }

    private var modeBadgeText: String? {
        guard doc.isAdvancedMode else { return nil }
        return doc.isBuiltInPreset
            ? HoyiV010Strings.string("curve_badge_advanced_preset", language: strings.language)
            : HoyiV010Strings.string("curve_badge_advanced_custom", language: strings.language)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: Operation + Advanced badge + Status
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.pressure)
                        Text(operationTitle)
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.pressure)
                        if let modeBadgeText {
                            pillLabel(modeBadgeText, color: theme.pressure)
                        }
                    }

                    Text(doc.name)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)

                    Text(AiCurveWritePresentation.headerSubtitle(for: doc, localeIsZh: isZh))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }

                Spacer(minLength: 4)

                statusPill
            }

            // Mandatory zero-direct-write / zero-control boundary note
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.muted)
                Text(strings.bi("不直写 · 不控机 · 仅在原生编辑器中确认后保存", "Draft only · No direct write · No machine control"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 550)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Unified smooth spline preview (supports Schema 1–3 & Schema 4 1–20 stages)
            CustomCurveSparklineView(document: doc, showAxes: true, showAreaFill: true)
                .frame(maxWidth: .infinity)
                .frame(height: doc.isAdvancedMode ? 148 : 132)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

            // Key parameter chips
            HStack(spacing: 10) {
                metricTag("\(doc.temperatureC)°C", color: theme.temperature)
                metricTag("\(waterMl) mL", color: theme.water)
                metricTag(
                    stageCount == 1
                        ? HoyiV010Strings.string("curve_stage_single", language: strings.language)
                        : HoyiV010Strings.format("curve_stage_count_format", language: strings.language, stageCount),
                    color: theme.ink
                )
                if effectiveTargetWeightHg > 0 {
                    metricTag(
                        "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: effectiveTargetWeightHg)) g",
                        color: theme.weight
                    )
                }
                Spacer(minLength: 0)
                Text(controlModeLabel)
                    .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
            }

            if let adv = doc.advancedProfile, adv.requiresScale {
                HStack(spacing: 6) {
                    Image(systemName: "scalemass.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.weight)
                    Text(HoyiV010Strings.string("curve_advanced_requires_scale", language: strings.language))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.weight)
                    if adv.compensationHundredthsGram != 0 {
                        let comp = CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: adv.compensationHundredthsGram)
                        Text(HoyiV010Strings.format("curve_advanced_compensation_label", language: strings.language, comp))
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
            }

            // Full 1–20 stage diff when updating an existing curve
            if let before = item.proposal.before {
                beforeAfterDiffSection(before: before, after: doc)
            }

            // Full 1–20 stage recipe breakdown (never truncated) for Schema 4 proposals
            if doc.isAdvancedMode {
                fullStageSummarySection(for: doc)
            }

            // Status-gated actions (>= 48x48pt)
            footerActionArea
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_curve_proposal_card_\(item.id)")
    }

    @ViewBuilder
    private var statusPill: some View {
        switch item.status {
        case .pending:
            pillLabel(strings.bi("待确认", "Pending"), color: theme.pressure)
        case .saved:
            pillLabel(strings.bi("已保存", "Saved"), color: theme.success)
        case .undone:
            pillLabel(strings.bi("已撤销", "Undone"), color: theme.muted)
        case .stale:
            pillLabel(strings.bi("已过期", "Expired"), color: theme.preheatAmber)
        case .cancelled:
            pillLabel(strings.bi("已放弃", "Dismissed"), color: theme.muted)
        }
    }

    private func pillLabel(_ text: String, color: Color) -> some View {
        Text(text)
            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(color.opacity(theme.isDark ? 0.20 : 0.12)))
    }

    private func metricTag(_ text: String, color: Color) -> some View {
        Text(verbatim: text)
            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
            .foregroundStyle(color)
    }

    private func beforeAfterDiffSection(before: CustomCurveDocument, after: CustomCurveDocument) -> some View {
        let changes = AiCurveRecipeChanges.from(before: before, after: after, localeIsZh: isZh)
        return VStack(alignment: .leading, spacing: 5) {
            Text(strings.bi("与原曲线对比（\(changes.count) 项变更）", "Changes vs Current (\(changes.count))"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)

            if changes.isEmpty {
                Text(strings.bi("与当前保存参数一致。", "Matches the currently saved curve."))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            } else {
                ForEach(Array(changes.enumerated()), id: \.offset) { _, change in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(change.label)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.muted)
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(change.before)
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .strikethrough(true, color: theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("→")
                                .hoyiTypography(.caption, weightOverride: 700)
                                .foregroundStyle(theme.pressure)
                            Text(change.after)
                                .hoyiTypography(.caption, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: 10, photoWallpaper: photoWallpaper)
    }

    private func fullStageSummarySection(for doc: CustomCurveDocument) -> some View {
        let lines = AiCurveWritePresentation.recipeLines(for: doc, localeIsZh: isZh)
        return VStack(alignment: .leading, spacing: 5) {
            Text(strings.bi("全部分段明细（\(lines.count) 段）", "All Stages (\(lines.count))"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)
            ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                let accentColor: Color = {
                    if let stage = doc.advancedProfile?.stages[safe: idx] {
                        if stage.action.isFlow { return theme.tokens.waterFlow.color }
                        if stage.action.isBloom { return theme.muted }
                    }
                    return theme.pressure
                }()
                HStack(alignment: .top, spacing: 7) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(accentColor)
                        .frame(width: 3.5, height: 14)
                        .padding(.top, 2)
                    Text(verbatim: line)
                        .hoyiTypography(.caption, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                        .monospacedDigit()
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: 10, photoWallpaper: photoWallpaper)
    }

    @ViewBuilder
    private var footerActionArea: some View {
        switch item.status {
        case .pending:
            HStack(spacing: 8) {
                Button(action: onOpenInEditor) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                        Text(doc.isAdvancedMode
                            ? strings.bi("在高级曲线编辑器中打开确认", "Open in Advanced Editor to Confirm")
                            : strings.bi("在曲线编辑器中打开确认", "Open in Curve Editor to Confirm"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("ai_curve_proposal_open_\(item.id)")

                if let onDismissProposal {
                    Button(action: onDismissProposal) {
                        Text(strings.bi("放弃", "Dismiss"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("ai_curve_proposal_dismiss_\(item.id)")
                }
            }
        case .saved:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.success)
                Text(strings.bi("已由你在曲线编辑器中手动保存。", "Manually saved by you in the curve editor."))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.success)
            }
            .padding(.top, 2)
        case .stale:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 1)
                Text(strings.bi(
                    "此曲线草稿已过期（曲线库已更新、配置已切换或已恢复备份），请向 HOYI.AI 重新生成。",
                    "This curve draft expired after a library, profile, or backup change. Ask HOYI.AI to generate a fresh draft."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning, cornerRadius: 10, photoWallpaper: photoWallpaper)
        case .undone:
            Text(strings.bi("此操作已撤销。", "This action was undone."))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        case .cancelled:
            Text(strings.bi("你已放弃此曲线草稿。", "You dismissed this curve draft."))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }
}

// MARK: - Display-Only Curve Recommendation Card (`present_curve_cards`, strictly `writes: false`)

/// Verified read-only curve recommendation card reusing the exact same unified
/// `CurveStageSparklineView` spline renderer (supporting `"local"`, `"factory-v3"`, and
/// `"advanced-preset"` with full 1–20 stage summaries). Tapping navigates to the Extraction tab
/// without auto-starting extraction or mutating any store.
struct AiCurveRecommendationCardView: View {
    let card: AiCurveRecommendationCard
    var photoWallpaper: Bool = false
    let onOpenInExtraction: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isZh: Bool {
        strings.language == .chinese
    }

    private var sparklineSegments: [CurveStageSegment] {
        Self.buildStageSegments(from: card.stages)
    }

    private var totalWaterMl: Int {
        let fallback = card.stages.reduce(0.0) { $0 + max(0.0, $1.waterMl) }
        return max(1, Int((card.totalWaterLimitMl ?? fallback).rounded()))
    }

    private var hasFlowFallback: Bool {
        let hasFlow = card.stages.contains {
            $0.action == "flow" || $0.controlMode.lowercased().contains("flow")
        }
        let hasPressure = card.stages.contains {
            $0.action == "pressure_constant"
                || $0.action == "pressure_follow"
                || ($0.action == nil && !$0.controlMode.lowercased().contains("flow") && $0.controlMode.lowercased() != "bloom")
        }
        return hasFlow && !hasPressure
    }

    private var originLabel: String {
        card.badgeLabel(localeIsZh: isZh)
    }

    private var badgeTint: Color {
        switch card.source {
        case .advancedPreset:
            return theme.pressure
        case .local where card.isAdvanced:
            return theme.pressure
        default:
            return theme.tokens.waterFlow.color
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(originLabel)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(badgeTint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(badgeTint.opacity(theme.isDark ? 0.20 : 0.12)))
                        Text(strings.bi("只读推荐 · 不直写 · 不控机", "Read-only · No write · No auto-start"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }

                    Text(card.name)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)

                    Text(card.headerSubtitle(localeIsZh: isZh))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                Spacer(minLength: 4)
            }

            if !sparklineSegments.isEmpty {
                CurveStageSparklineView(
                    stages: sparklineSegments,
                    totalWaterMl: totalWaterMl,
                    showAxes: true,
                    showAreaFill: true,
                    hasFlowFallback: hasFlowFallback
                )
                .frame(maxWidth: .infinity)
                .frame(height: card.isAdvanced ? 132 : 118)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            }

            if card.isAdvanced && !card.stages.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(card.stages.enumerated()), id: \.offset) { idx, stage in
                        let line = Self.formatCardStageLine(stage, index: idx, totalCount: card.stages.count, isZh: isZh)
                        let accentColor: Color = {
                            if stage.action == "flow" || stage.controlMode.lowercased().contains("flow") {
                                return theme.tokens.waterFlow.color
                            }
                            if stage.action == "bloom" || stage.controlMode.lowercased() == "bloom" {
                                return theme.muted
                            }
                            return theme.pressure
                        }()
                        HStack(alignment: .top, spacing: 7) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(accentColor)
                                .frame(width: 3.5, height: 14)
                                .padding(.top, 2)
                            Text(verbatim: line)
                                .hoyiTypography(.caption, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.innerCell, cornerRadius: 10, photoWallpaper: photoWallpaper)
            }

            if let reason = card.reason, !reason.isEmpty {
                Text(reason)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button(action: onOpenInExtraction) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 14, weight: .semibold))
                    Text(strings.bi("进入萃取页（不自动启动）", "Open Extraction (No Auto-Start)"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("ai_curve_recommend_open_\(card.id)")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_curve_recommend_card_\(card.id)")
    }

    static func buildStageSegments(from stages: [AiCurveCardStage]) -> [CurveStageSegment] {
        guard !stages.isEmpty else { return [] }
        let weights: [Double] = stages.map { stage in
            if let exitType = stage.exitType, let exitVal = stage.exitValue, exitVal > 0 {
                switch exitType {
                case "time":
                    return min(max(exitVal * 0.9, 6.0), 36.0)
                case "water":
                    return min(max(exitVal * 0.5, 6.0), 36.0)
                default:
                    return min(max(exitVal, 6.0), 36.0)
                }
            }
            return stage.waterMl > 0 ? stage.waterMl : 10.0
        }
        let total = max(weights.reduce(0.0, +), 1.0)
        var cursor = 0.0
        return stages.enumerated().map { idx, stage in
            let visualKind: CurveStageVisualKind
            if let action = stage.action {
                switch action {
                case "pressure_follow": visualKind = .pressureFollow
                case "flow": visualKind = .flow
                case "bloom": visualKind = .bloom
                default: visualKind = .pressureConstant
                }
            } else if stage.controlMode.lowercased() == "bloom" {
                visualKind = .bloom
            } else if stage.controlMode.lowercased().contains("flow") {
                visualKind = .flow
            } else {
                visualKind = .pressureConstant
            }

            let isFlow = visualKind.isFlow
            let maxScale = isFlow ? 10.0 : 12.0
            let normalizedY = visualKind.isBloom
                ? 0.0
                : min(max((stage.target ?? 0.0) / maxScale, 0.0), 1.0)
            let startX = cursor / total
            cursor += weights[idx]
            let endX = idx + 1 == stages.count ? 1.0 : cursor / total

            let exitAnnotation: CurveStageExitAnnotation? = {
                guard let exitType = stage.exitType, let exitVal = stage.exitValue else { return nil }
                let kind: CurveStageExitAnnotation.Kind
                let rawValue: Int
                switch exitType {
                case "weight":
                    kind = .weight
                    rawValue = Int((exitVal * 100.0).rounded())
                case "time":
                    kind = .time
                    rawValue = Int(exitVal.rounded())
                case "water":
                    kind = .water
                    rawValue = Int((exitVal * 10.0).rounded())
                default:
                    return nil
                }
                return CurveStageExitAnnotation(
                    stageIndex: idx,
                    stageNumber: idx + 1,
                    stageName: stage.name ?? "",
                    kind: kind,
                    rawValue: rawValue,
                    isFinalStage: idx + 1 == stages.count
                )
            }()

            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: isFlow,
                visualKind: visualKind,
                exitAnnotation: exitAnnotation
            )
        }
    }

    private static func formatCardStageLine(
        _ stage: AiCurveCardStage,
        index: Int,
        totalCount: Int,
        isZh: Bool
    ) -> String {
        let trimmedName = (stage.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = trimmedName.isEmpty
            ? (isZh ? "阶段 \(index + 1)" : "Stage \(index + 1)")
            : "#\(index + 1) \(trimmedName)"
        let posix = Locale(identifier: "en_US_POSIX")
        let actionText: String
        let effectiveAction = stage.action ?? stage.controlMode
        switch effectiveAction {
        case "bloom":
            actionText = isZh ? "停泵闷蒸" : "Bloom (pump off)"
        case "flow":
            let v = String(format: "%.1f", locale: posix, stage.target ?? 0)
            actionText = isZh ? "控流 \(v) mL/s" : "Flow \(v) mL/s"
        case "pressure_follow":
            let v = String(format: "%.1f", locale: posix, stage.target ?? 0)
            actionText = isZh ? "跟随压 \(v) bar" : "Follow \(v) bar"
        default:
            let v = String(format: "%.1f", locale: posix, stage.target ?? 0)
            actionText = isZh ? "恒压 \(v) bar" : "Constant \(v) bar"
        }

        var parts = [title, actionText]
        if let exitType = stage.exitType, let exitVal = stage.exitValue {
            let isFinal = index + 1 == totalCount
            switch exitType {
            case "weight":
                let g = String(format: "%.1f", locale: posix, exitVal)
                parts.append(isZh ? (isFinal ? "达 \(g) g 停止" : "达 \(g) g 切段") : (isFinal ? "Stop at \(g) g" : "Cut at \(g) g"))
            case "time":
                let s = Int(exitVal.rounded())
                parts.append(isZh ? "持续 \(s) s" : "Hold \(s) s")
            case "water":
                let ml = String(format: "%.0f", locale: posix, exitVal)
                parts.append(isZh ? (isFinal ? "出水 \(ml) mL 停止" : "出水 \(ml) mL 切段") : (isFinal ? "Stop at \(ml) mL" : "Cut at \(ml) mL"))
            default:
                break
            }
        }
        return parts.joined(separator: " · ")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
