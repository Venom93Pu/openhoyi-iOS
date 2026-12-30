import HoyiData
import HoyiNetwork
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Pinned external Open MCP Proposal Approval Inbox.
///
/// Enforces:
/// - Bounded short list (`<= 20`) rendered strictly with `VStack` (zero `LazyVStack`).
/// - Curve proposals reuse the single unified smooth `CustomCurveSparklineView` / `CurveStageSparklineView`
///   pipeline (pressure blue + flow cyan + C¹ gradient bridge, zero secondary polyline renderer).
/// - Sequence proposals reuse `SequenceTimelinePreviewView` and surface alarm-red > 2.0 bar warnings.
/// - Explicit `不直写 · 不控机` boundary notice and Apple HIG button order:
///   **left `拒绝` (`open_mcp_proposal_dismiss_<id>`) / right `审阅并确认` (`open_mcp_proposal_review_<id>`)**,
///   both `>= 48×48pt`.
struct OpenMcpProposalInboxView: View {
    @Bindable var store: AppShellStore
    let coordinator: AppLanCoordinator
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var reviewBusyProposalId: String? = nil
    @State private var staleNoticeProposalId: String? = nil
    @State private var hapticTick: Int = 0

    private var pendingEntries: [OpenMcpProposalInbox.Entry] {
        coordinator.pendingProposals
    }

    private var recentResolvedEntries: [OpenMcpProposalInbox.Entry] {
        Array(coordinator.allProposals.filter { $0.status != .pending }.prefix(3))
    }

    var body: some View {
        HoyiGroupedSection(
            title: pendingEntries.isEmpty
                ? strings.bi("待审外部提案审批箱", "External Proposal Approval Inbox")
                : strings.bi("待审外部提案审批箱（\(pendingEntries.count)）", "External Proposal Approval Inbox (\(pendingEntries.count))"),
            footer: strings.bi(
                "所有外部 MCP 草稿仅入箱等待核对，绝不静默写入主数据，也绝不控制咖啡机；只有你在原生编辑器中手动点击「保存」后才会生效。",
                "External MCP drafts wait here for review and never write silently or control hardware. Changes apply only after you manually tap Save in the native editor."
            ),
            photoWallpaper: photoWallpaper,
            spacing: 12
        ) {
            if pendingEntries.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "tray")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("当前没有待审外部提案", "No Pending External Proposals"))
                            .hoyiTypography(.auxiliary, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "当已授权客户端调用提案工具（propose_*）时，草稿卡片将置顶出现在此处。",
                            "When an authorized client queues a draft via propose_* tools, its review card appears here."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 12) {
                    ForEach(pendingEntries, id: \.proposalId) { entry in
                        OpenMcpProposalCardView(
                            entry: entry,
                            photoWallpaper: photoWallpaper,
                            isOpeningReview: reviewBusyProposalId == entry.proposalId,
                            showStaleNotice: staleNoticeProposalId == entry.proposalId,
                            onDismiss: {
                                hapticTick &+= 1
                                Task {
                                    await store.dismissMcpProposal(proposalId: entry.proposalId)
                                }
                            },
                            onReviewAndConfirm: {
                                hapticTick &+= 1
                                reviewBusyProposalId = entry.proposalId
                                staleNoticeProposalId = nil
                                Task {
                                    let opened = await store.openMcpProposalForReview(entry)
                                    reviewBusyProposalId = nil
                                    if !opened {
                                        staleNoticeProposalId = entry.proposalId
                                    }
                                }
                            }
                        )
                    }
                }
            }

            if !recentResolvedEntries.isEmpty {
                HoyiHairlineDivider()
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("最近处理记录", "Recently Resolved"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.muted)
                    ForEach(recentResolvedEntries, id: \.proposalId) { entry in
                        OpenMcpResolvedProposalRow(entry: entry)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("open_mcp_proposal_inbox")
        .hoyiHaptic(.selection, trigger: hapticTick)
        .hoyiTypeBoundary()
    }
}

// MARK: - Single Pending Proposal Card

private struct OpenMcpProposalCardView: View {
    let entry: OpenMcpProposalInbox.Entry
    let photoWallpaper: Bool
    let isOpeningReview: Bool
    let showStaleNotice: Bool
    let onDismiss: () -> Void
    let onReviewAndConfirm: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var domainIcon: String {
        switch entry.domain {
        case .curve: return "waveform.path.ecg"
        case .bean: return "leaf.fill"
        case .sequence: return "list.bullet.rectangle.portrait"
        case .brewReview: return "square.and.pencil"
        }
    }

    private var domainAccent: Color {
        switch entry.domain {
        case .curve: return theme.pressure
        case .bean: return theme.success
        case .sequence: return theme.tokens.waterFlow.color
        case .brewReview: return theme.pressure
        }
    }

    private var domainTitle: String {
        switch entry.domain {
        case .curve:
            return strings.bi("自定义曲线提案", "Custom Curve Proposal")
        case .bean:
            return strings.bi("咖啡豆档案提案", "Bean Archive Proposal")
        case .sequence:
            return strings.bi("编排序列提案", "Sequence Proposal")
        case .brewReview:
            return strings.bi("冲煮复盘提案", "Brew Review Proposal")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header: Domain badge, client origin, title & timestamp
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: domainIcon)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(domainAccent)
                        Text(domainTitle)
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(domainAccent)
                    }
                    Text(entry.title.isEmpty ? domainTitle : entry.title)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 3) {
                    Text(entry.clientName.isEmpty ? strings.bi("外部客户端", "External Client") : entry.clientName)
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.selected))

                    Text(LanUiFormatters.formatEpochTime(entry.createdAtMs, zh: strings.language == .chinese))
                        .hoyiTypography(.navBottomLabel, weightOverride: 400, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }

            // Explicit non-negotiable safety note
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.muted)
                Text(strings.bi("不直写 · 不控机 · 仅在原生编辑器中确认后保存", "No direct write · No machine control · Saves only in native editor"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 550)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Typed domain preview (reusing unified spline / sequence timeline previews)
            OpenMcpProposalDomainPreviewView(entry: entry, photoWallpaper: photoWallpaper)

            if showStaleNotice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 1)
                    Text(strings.bi(
                        "原记录已发生变更，此提案已自动标记过期以防覆盖最新数据。",
                        "Underlying data changed; this proposal was marked expired to prevent overwriting."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: 10, photoWallpaper: photoWallpaper)
            }

            // Strictly Apple HIG order: Left `拒绝` / Right `审阅并确认` (>= 48x48pt)
            HStack(spacing: 10) {
                Button(action: onDismiss) {
                    Text(strings.bi("拒绝", "Dismiss"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isOpeningReview)
                .accessibilityIdentifier("open_mcp_proposal_dismiss_\(entry.proposalId)")

                Button(action: onReviewAndConfirm) {
                    HStack(spacing: 6) {
                        if isOpeningReview {
                            ProgressView()
                                .tint(theme.onPrimary)
                                .scaleEffect(0.85)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(strings.bi("审阅并确认", "Review & Confirm"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(isOpeningReview)
                .accessibilityIdentifier("open_mcp_proposal_review_\(entry.proposalId)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .overlay(
            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
        )
        .hoyiTypeBoundary()
    }
}

// MARK: - Typed Proposal Preview (Curve Spline / Sequence Timeline / Bean / Brew Review)

private struct OpenMcpProposalDomainPreviewView: View {
    let entry: OpenMcpProposalInbox.Entry
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Group {
            switch entry.domain {
            case .curve:
                if let proposal = try? entry.decodeCurveProposal() {
                    OpenMcpCurveProposalPreview(proposal: proposal, photoWallpaper: photoWallpaper)
                } else {
                    summaryFallback
                }
            case .sequence:
                if let proposal = try? entry.decodeSequenceProposal() {
                    OpenMcpSequenceProposalPreview(proposal: proposal, photoWallpaper: photoWallpaper)
                } else {
                    summaryFallback
                }
            case .bean:
                if let proposal = try? entry.decodeBeanProposal() {
                    OpenMcpBeanProposalPreview(proposal: proposal, summary: entry.summary, photoWallpaper: photoWallpaper)
                } else {
                    summaryFallback
                }
            case .brewReview:
                if let proposal = try? entry.decodeReviewProposal() {
                    OpenMcpBrewReviewProposalPreview(proposal: proposal, summary: entry.summary, photoWallpaper: photoWallpaper)
                } else {
                    summaryFallback
                }
            }
        }
        .hoyiTypeBoundary()
    }

    @ViewBuilder
    private var summaryFallback: some View {
        if !entry.summary.isEmpty {
            Text(entry.summary)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)
        }
    }
}

private struct OpenMcpCurveProposalPreview: View {
    let proposal: DomainCustomCurveProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var doc: CustomCurveDocument { proposal.after }

    private var waterMl: Int {
        doc.totalWaterLimitMl ?? (doc.assignedWaterTenthsMl / 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Reuses the exact unified Fritsch–Carlson smooth spline pipeline (`CurveStageSparklineView`)
            CustomCurveSparklineView(document: doc, showAxes: true, showAreaFill: true)
                .frame(maxWidth: .infinity)
                .frame(height: 120)
                .padding(8)
                .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)

            HStack(spacing: 10) {
                Text("\(doc.temperatureC)°C")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(theme.temperature)
                Text("\(waterMl) mL")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(theme.water)
                Text("\(doc.stages.count)\(strings.bi("段", " stg"))")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(theme.ink)
                if doc.targetHundredthsGram > 0 {
                    Text(String(format: "%.1f g", Double(doc.targetHundredthsGram) / 100.0))
                        .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                        .foregroundStyle(theme.weight)
                }
                Spacer(minLength: 0)
            }

            if let before = proposal.before {
                let beforeWater = before.totalWaterLimitMl ?? (before.assignedWaterTenthsMl / 10)
                Text("\(before.temperatureC)°C → \(doc.temperatureC)°C · \(beforeWater) mL → \(waterMl) mL · \(before.stages.count) → \(doc.stages.count)\(strings.bi("段", " stg"))")
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpSequenceProposalPreview: View {
    let proposal: DomainSequenceProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let runs = proposal.after.buildRuns()
        let totalWaterMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
        let totalSeconds = runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }

        VStack(alignment: .leading, spacing: 8) {
            if proposal.hasHighPressureChannelingRisk {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(theme.alarm)
                        .padding(.top, 1)
                    Text(strings.bi(
                        "含 > 2.0 bar 非流速压力段，手冲存在通道效应风险，请在编辑器中核对。",
                        "Contains > 2.0 bar pressure stage (channeling risk). Review carefully in editor."
                    ))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.alarm)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticAlarm, cornerRadius: 10, photoWallpaper: photoWallpaper)
            }

            SequenceTimelinePreviewView(document: proposal.after, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .padding(8)
                .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)

            Text("\(runs.count)\(strings.bi("轮", " runs")) · \(totalWaterMl) mL · ~\(totalSeconds)s")
                .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                .foregroundStyle(theme.muted)
        }
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpBeanProposalPreview: View {
    let proposal: DomainBeanProposal
    let summary: String
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(proposal.beanName)
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                if let mg = proposal.initialMg {
                    Text("\(BeanQuantity.formatGrams(mg)) g")
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .foregroundStyle(theme.weight)
                }
            }

            let details: [String] = [
                proposal.roaster,
                proposal.country,
                proposal.process,
                proposal.roastLevel,
                proposal.flavorNotes,
            ].compactMap { val in
                guard let trimmed = val?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                    return nil
                }
                return trimmed
            }

            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !summary.isEmpty {
                Text(summary)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpBrewReviewProposalPreview: View {
    let proposal: DomainBrewReviewProposal
    let summary: String
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let rating = proposal.after.rating {
                Text("\(strings.bi("评分", "Rating")): \(rating)/5")
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .foregroundStyle(theme.preheatAmber)
            }
            if !proposal.after.taste.isEmpty {
                Text("\(strings.bi("风味", "Taste")): \(proposal.after.taste)")
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !proposal.after.nextAdjustment.isEmpty {
                Text("\(strings.bi("调整", "Next")): \(proposal.after.nextAdjustment)")
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if proposal.after.rating == nil && proposal.after.taste.isEmpty && proposal.after.nextAdjustment.isEmpty && !summary.isEmpty {
                Text(summary)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
    }
}

private struct OpenMcpResolvedProposalRow: View {
    let entry: OpenMcpProposalInbox.Entry

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var statusText: String {
        switch entry.status {
        case .pending: return strings.bi("待确认", "Pending")
        case .accepted: return strings.bi("已保存", "Saved")
        case .dismissed: return strings.bi("已拒绝", "Dismissed")
        case .expired: return strings.bi("已过期", "Expired")
        }
    }

    private var statusColor: Color {
        switch entry.status {
        case .pending: return theme.pressure
        case .accepted: return theme.success
        case .dismissed: return theme.muted
        case .expired: return theme.preheatAmber
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(entry.title)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(statusText)
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(statusColor)
        }
        .hoyiTypeBoundary()
    }
}
