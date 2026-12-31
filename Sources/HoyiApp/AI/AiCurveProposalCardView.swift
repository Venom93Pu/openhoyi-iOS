import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Transcript card for an AI custom-curve draft proposal (`DomainCustomCurveProposal`).
///
/// Reuses the single unified smooth `CustomCurveSparklineView` / `CurveStageSparklineView`
/// (pressure blue `#2B62D6`/`#6CA0FF` + flow cyan `#00758F`/`#4AC3D4` + C¹ gradient bridge)
/// and enforces explicit zero-direct-write / zero-machine-control messaging.
struct AiCurveProposalCardView: View {
    let item: AiDisplayedCurveProposal
    var photoWallpaper: Bool = false
    let onOpenInEditor: () -> Void
    var onDismissProposal: (() -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var doc: CustomCurveDocument {
        item.proposal.after
    }

    private var operationTitle: String {
        switch item.proposal.operation {
        case .create:
            return strings.bi("新建自定义曲线草稿", "New Custom Curve Draft")
        case .replace:
            return strings.bi("修改自定义曲线草稿", "Update Custom Curve Draft")
        case .copyFromFactory:
            return strings.bi("基于工厂曲线派生草稿", "Copy from Factory Curve Draft")
        case .transcribeScreenshot:
            return strings.bi("识图提取曲线草稿", "Transcribed Curve Draft")
        }
    }

    private var waterMl: Int {
        doc.totalWaterLimitMl ?? (doc.assignedWaterTenthsMl / 10)
    }

    private var controlModeLabel: String {
        if doc.controlMode == .flow {
            return strings.bi("变流控制", "Flow Control")
        }
        return doc.configuration != nil
            ? strings.bi("进阶压力", "Advanced Pressure")
            : strings.bi("经典压力", "Classic Pressure")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row: Operation + Safety badge + Revision
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform.path.ecg")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(theme.pressure)
                        Text(operationTitle)
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.pressure)
                    }

                    Text(doc.name)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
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

            // Unified pressure-blue / flow-cyan smooth spline preview with C1 gradient bridge
            CustomCurveSparklineView(document: doc, showAxes: true, showAreaFill: true)
                .frame(maxWidth: .infinity)
                .frame(height: 132)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

            // Key parameter chips
            HStack(spacing: 10) {
                metricTag("\(doc.temperatureC)°C", color: theme.temperature)
                metricTag("\(waterMl) mL", color: theme.water)
                metricTag("\(doc.stages.count)\(strings.bi("段", " stg"))", color: theme.ink)
                if doc.targetHundredthsGram > 0 {
                    metricTag(
                        String(format: "%.1f g", Double(doc.targetHundredthsGram) / 100.0),
                        color: theme.weight
                    )
                }
                Spacer(minLength: 0)
                Text(controlModeLabel)
                    .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
            }

            // Concise diff summary when updating an existing curve
            if let before = item.proposal.before {
                beforeAfterDiffRow(before: before, after: doc)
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
        case .undone:
            Text(strings.bi("此操作已撤销。", "This action was undone."))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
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
        Text(text)
            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func beforeAfterDiffRow(before: CustomCurveDocument, after: CustomCurveDocument) -> some View {
        let beforeWater = before.totalWaterLimitMl ?? (before.assignedWaterTenthsMl / 10)
        let afterWater = after.totalWaterLimitMl ?? (after.assignedWaterTenthsMl / 10)
        VStack(alignment: .leading, spacing: 3) {
            Text(strings.bi("与原曲线对比", "Changes vs Current"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)
            Text("\(before.temperatureC)°C → \(after.temperatureC)°C · \(beforeWater) mL → \(afterWater) mL · \(before.stages.count) → \(after.stages.count)\(strings.bi("段", " stg"))")
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
        }
        .padding(8)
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
                        Text(strings.bi("在曲线编辑器中打开确认", "Open in Curve Editor to Confirm"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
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

/// Verified read-only curve recommendation card reusing the exact same pressure-blue / flow-cyan
/// `CurveStageSparklineView` spline renderer. Tapping navigates to the Extraction tab without
/// auto-starting extraction or mutating any store.
struct AiCurveRecommendationCardView: View {
    let card: AiCurveRecommendationCard
    var photoWallpaper: Bool = false
    let onOpenInExtraction: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var sparklineSegments: [CurveStageSegment] {
        Self.buildStageSegments(from: card.stages)
    }

    private var totalWaterMl: Int {
        let fallback = card.stages.reduce(0.0) { $0 + max(0.0, $1.waterMl) }
        return max(1, Int((card.totalWaterLimitMl ?? fallback).rounded()))
    }

    private var hasFlowFallback: Bool {
        card.stages.contains { $0.controlMode.lowercased().contains("flow") }
    }

    private var originLabel: String {
        if card.origin.lowercased() == "factory" {
            return strings.bi("工厂曲线", "Factory")
        }
        return strings.bi("自建曲线", "Custom")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(originLabel)
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.tokens.waterFlow.color)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.tokens.waterFlow.color.opacity(theme.isDark ? 0.20 : 0.12)))
                        Text(strings.bi("只读推荐 · 不直写 · 不控机", "Read-only · No write · No auto-start"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }

                    Text(card.name)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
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
                .frame(height: 118)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
            }

            HStack(spacing: 10) {
                Text("\(card.temperatureC)°C")
                    .foregroundStyle(theme.temperature)
                Text("\(totalWaterMl) mL")
                    .foregroundStyle(theme.water)
                Text("\(card.stageCount)\(strings.bi("段", " stg"))")
                    .foregroundStyle(theme.ink)
                if let weight = card.targetWeightGrams, weight > 0 {
                    Text(String(format: "%.1f g", weight))
                        .foregroundStyle(theme.weight)
                }
                Spacer(minLength: 0)
            }
            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)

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
        let weights = stages.map { $0.waterMl > 0 ? $0.waterMl : 10.0 }
        let total = max(weights.reduce(0.0, +), 1.0)
        var cursor = 0.0
        return stages.enumerated().map { idx, stage in
            let isFlow = stage.controlMode.lowercased().contains("flow")
            let maxScale = isFlow ? 10.0 : 12.0
            let normalizedY = min(max((stage.target ?? 0.0) / maxScale, 0.0), 1.0)
            let startX = cursor / total
            cursor += weights[idx]
            let endX = cursor / total
            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: isFlow
            )
        }
    }
}
