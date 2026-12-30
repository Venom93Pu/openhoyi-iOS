import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Transcript card for Bean v3, Curve Sequence, and Brew Review draft proposals.
///
/// - Bean v3: renders structured old → new field diffs across all 25 v3 fields.
/// - Curve Sequence: reuses `SequenceTimelinePreviewView` and surfaces a fixed alarm-red
///   `#D9413C/#CF403D` channeling warning banner whenever `hasHighPressureChannelingRisk == true`.
/// - Brew Review: renders structured before → after note diffs.
struct AiActionProposalCardView: View {
    let item: AiDisplayedActionProposal
    var photoWallpaper: Bool = false
    let onOpenInEditor: () -> Void
    var onDismissProposal: (() -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow

            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(theme.muted)
                Text(strings.bi("不直写 · 不控机 · 需在原生编辑器中由你手动保存", "Draft only · No direct write · Manual Save required"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 550)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            switch item.typedProposal {
            case .bean(let proposal):
                AiBeanProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                    .hoyiTypeBoundary()
            case .sequence(let proposal):
                AiSequenceProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                    .hoyiTypeBoundary()
            case .brewReview(let proposal):
                AiBrewReviewProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                    .hoyiTypeBoundary()
            }

            footerActionArea
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_action_proposal_card_\(item.id)")
    }

    private var headerRow: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: domainIconName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(domainAccentColor)
                    Text(domainCategoryTitle)
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(domainAccentColor)
                }

                Text(primaryHeadline)
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            statusPill
        }
    }

    private var domainIconName: String {
        switch item.typedProposal {
        case .bean: return "leaf.fill"
        case .sequence: return "list.bullet.rectangle.portrait"
        case .brewReview: return "square.and.pencil"
        }
    }

    private var domainAccentColor: Color {
        switch item.typedProposal {
        case .bean: return theme.success
        case .sequence: return theme.tokens.waterFlow.color
        case .brewReview: return theme.pressure
        }
    }

    private var domainCategoryTitle: String {
        switch item.typedProposal {
        case .bean(let proposal):
            switch proposal.operation {
            case "create_bean_batch":
                return strings.bi("新建豆款批次草稿", "New Bean Batch Draft")
            case "add_batch_to_bean":
                return strings.bi("追加豆款批次草稿", "Add Batch to Bean Draft")
            case "update_bean_flavor":
                return strings.bi("更新豆款风味草稿", "Update Bean Flavor Draft")
            default:
                return strings.bi("编辑豆款与批次档案草稿", "Edit Bean Profile Draft")
            }
        case .sequence(let proposal):
            switch proposal.operation {
            case "replace":
                return strings.bi("修改编排序列草稿", "Update Sequence Draft")
            case "copy_from_preset":
                return strings.bi("基于预设派生序列草稿", "Copy Preset Sequence Draft")
            default:
                return strings.bi("新建编排序列草稿", "New Sequence Draft")
            }
        case .brewReview:
            return strings.bi("冲煮复盘笔记草稿", "Brew Review Notes Draft")
        }
    }

    private var primaryHeadline: String {
        switch item.typedProposal {
        case .bean(let proposal):
            return proposal.beanName
        case .sequence(let proposal):
            return proposal.after.name
        case .brewReview(let proposal):
            if let bean = proposal.after.beanName, !bean.isEmpty {
                return strings.bi("单杯复盘 · \(bean)", "Shot Review · \(bean)")
            }
            return strings.bi("单杯复盘笔记", "Shot Review Notes")
        }
    }

    private var openButtonTitle: String {
        switch item.typedProposal {
        case .bean:
            return strings.bi("在豆仓编辑器中打开确认", "Open in Bean Editor to Confirm")
        case .sequence:
            return strings.bi("在序列编辑器中打开确认", "Open in Sequence Editor to Confirm")
        case .brewReview:
            return strings.bi("在复盘编辑器中打开确认", "Open in Review Editor to Confirm")
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch item.status {
        case .pending:
            pillLabel(strings.bi("待确认", "Pending"), color: domainAccentColor)
        case .saved:
            pillLabel(strings.bi("已保存", "Saved"), color: theme.success)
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

    @ViewBuilder
    private var footerActionArea: some View {
        switch item.status {
        case .pending:
            HStack(spacing: 8) {
                Button(action: onOpenInEditor) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 14, weight: .semibold))
                        Text(openButtonTitle)
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.80)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("ai_action_proposal_open_\(item.id)")

                if let onDismissProposal {
                    Button(action: onDismissProposal) {
                        Text(strings.bi("放弃", "Dismiss"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("ai_action_proposal_dismiss_\(item.id)")
                }
            }
        case .saved:
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.success)
                Text(strings.bi("已由你在原生编辑器中手动保存。", "Manually saved by you in the native editor."))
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
                    "此草稿已过期（原数据已更新、配置已切换或已恢复备份），请向 HOYI.AI 重新生成。",
                    "This draft expired because underlying data, profile, or backup changed. Ask HOYI.AI to generate a new draft."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning, cornerRadius: 10, photoWallpaper: photoWallpaper)
        case .cancelled:
            Text(strings.bi("你已放弃此草稿。", "You dismissed this draft."))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }
}

// MARK: - Bean v3 Diff Subview

private struct AiFieldDiffItem: Identifiable {
    let id: String
    let label: String
    let before: String?
    let after: String
}

private struct AiBeanProposalBodyView: View {
    let proposal: DomainBeanProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var diffItems: [AiFieldDiffItem] {
        var rows: [AiFieldDiffItem] = []

        func addDiff(_ key: String, label: String, before: String?, after: String?) {
            guard let after, !after.isEmpty else { return }
            let cleanBefore = before?.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleanBefore == after { return }
            rows.append(AiFieldDiffItem(id: key, label: label, before: cleanBefore, after: after))
        }

        if let initialMg = proposal.initialMg {
            rows.append(AiFieldDiffItem(
                id: "initialMg",
                label: strings.bi("入库净重", "Initial Weight"),
                before: nil,
                after: "\(BeanQuantity.formatGrams(initialMg)) g"
            ))
        }

        if let base = proposal.editBaseline {
            addDiff("beanName", label: strings.bi("豆名", "Bean Name"), before: base.beanName, after: proposal.beanName)
            addDiff("roaster", label: strings.bi("烘焙商", "Roaster"), before: base.roaster, after: proposal.roaster)
            addDiff("country", label: strings.bi("国家", "Country"), before: base.country, after: proposal.country)
            addDiff("region", label: strings.bi("产区", "Region"), before: base.region, after: proposal.region)
            addDiff("farm", label: strings.bi("庄园/处理厂", "Farm"), before: base.farm, after: proposal.farm)
            addDiff("process", label: strings.bi("处理法", "Process"), before: base.process, after: proposal.process)
            addDiff("variety", label: strings.bi("豆种", "Variety"), before: base.variety, after: proposal.variety)
            addDiff("altitude", label: strings.bi("海拔", "Altitude"), before: base.altitude, after: proposal.altitude)
            addDiff("roastLevel", label: strings.bi("烘焙度", "Roast Level"), before: base.roastLevel, after: proposal.roastLevel)
            if let agtron = proposal.agtron {
                addDiff("agtron", label: "Agtron", before: base.agtron.map(String.init), after: "\(agtron)")
            }
            if let rest = proposal.restDays {
                addDiff("restDays", label: strings.bi("养豆期", "Rest Days"), before: base.restDays.map { "\($0)d" }, after: "\(rest)d")
            }
            if let peak = proposal.peakDays {
                addDiff("peakDays", label: strings.bi("赏味期", "Peak Days"), before: base.peakDays.map { "\($0)d" }, after: "\(peak)d")
            }
            addDiff("brewStyle", label: strings.bi("冲煮倾向", "Brew Style"), before: base.brewStyle, after: proposal.brewStyle)
            if let dose = proposal.defaultDoseMg {
                addDiff("defaultDose", label: strings.bi("默认粉量", "Default Dose"), before: base.defaultDoseMg.map { "\(BeanQuantity.formatGrams($0)) g" }, after: "\(BeanQuantity.formatGrams(dose)) g")
            }
            if let rating = proposal.rating {
                addDiff("rating", label: strings.bi("评分", "Rating"), before: base.rating.map { "\($0)/5" }, after: "\(rating)/5")
            }
            addDiff("flavorNotes", label: strings.bi("风味描述", "Flavor Notes"), before: base.flavorNotes, after: proposal.flavorNotes)
            addDiff("brewNotes", label: strings.bi("冲煮笔记", "Brew Notes"), before: base.brewNotes, after: proposal.brewNotes)
            addDiff("lotCode", label: strings.bi("批次号", "Lot Code"), before: base.lotCode, after: proposal.lotCode)
            if let price = proposal.priceCents {
                let beforePrice = base.priceCents.map { String(format: "%.2f %@", Double($0) / 100.0, base.currency) }
                let afterPrice = String(format: "%.2f %@", Double(price) / 100.0, proposal.currency ?? BeanMetadataStore.defaultCurrency)
                addDiff("price", label: strings.bi("价格", "Price"), before: beforePrice, after: afterPrice)
            }
            addDiff("storageStatus", label: strings.bi("存放状态", "Storage Status"), before: localizedStorageStatus(base.storageStatus), after: proposal.storageStatus.map(localizedStorageStatus))
            addDiff("roastedOn", label: strings.bi("烘焙日期", "Roasted On"), before: base.roastedOn, after: proposal.roastedOn)
            addDiff("openedOn", label: strings.bi("开封日期", "Opened On"), before: base.openedOn, after: proposal.openedOn)
            addDiff("remark", label: strings.bi("批次备注", "Remark"), before: base.remark, after: proposal.remark)
            addDiff("defaultCurveId", label: strings.bi("默认推荐曲线", "Default Curve"), before: base.defaultCurveId, after: proposal.defaultCurveId)
        } else {
            addDiff("flavorNotes", label: strings.bi("风味描述", "Flavor Notes"), before: proposal.previousFlavor, after: proposal.flavorNotes)
            addDiff("roaster", label: strings.bi("烘焙商", "Roaster"), before: nil, after: proposal.roaster)
            addDiff("country", label: strings.bi("国家", "Country"), before: nil, after: proposal.country)
            addDiff("region", label: strings.bi("产区", "Region"), before: nil, after: proposal.region)
            addDiff("process", label: strings.bi("处理法", "Process"), before: nil, after: proposal.process)
            addDiff("variety", label: strings.bi("豆种", "Variety"), before: nil, after: proposal.variety)
            addDiff("roastLevel", label: strings.bi("烘焙度", "Roast Level"), before: nil, after: proposal.roastLevel)
            if let dose = proposal.defaultDoseMg {
                addDiff("defaultDose", label: strings.bi("默认粉量", "Default Dose"), before: nil, after: "\(BeanQuantity.formatGrams(dose)) g")
            }
            addDiff("roastedOn", label: strings.bi("烘焙日期", "Roasted On"), before: nil, after: proposal.roastedOn)
            addDiff("purchasedOn", label: strings.bi("购买日期", "Purchased On"), before: nil, after: proposal.purchasedOn)
            addDiff("openedOn", label: strings.bi("开封日期", "Opened On"), before: nil, after: proposal.openedOn)
            addDiff("remark", label: strings.bi("备注", "Remark"), before: nil, after: proposal.remark)
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(diffItems.prefix(12)) { row in
                AiDiffLineView(item: row)
            }
            if diffItems.count > 12 {
                Text(strings.bi("另有 \(diffItems.count - 12) 项字段可在编辑器中查看", "+\(diffItems.count - 12) more fields in editor"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func localizedStorageStatus(_ raw: String) -> String {
        switch raw.uppercased() {
        case BeanMetadataStore.statusStock: return strings("bean_v3_status_stock")
        case BeanMetadataStore.statusChilled: return strings("bean_v3_status_chilled")
        case BeanMetadataStore.statusFrozen: return strings("bean_v3_status_frozen")
        case BeanMetadataStore.statusTransit: return strings("bean_v3_status_transit")
        case BeanMetadataStore.statusDone: return strings("bean_v3_status_done")
        default: return raw
        }
    }
}

// MARK: - Curve Sequence Proposal Subview (Timeline + Alarm-Red > 2.0 bar Channeling Warning)

private struct AiSequenceProposalBodyView: View {
    let proposal: DomainSequenceProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var runs: [CurveSequenceDocument.PlannedRun] {
        proposal.after.buildRuns()
    }

    private var totalWaterMl: Int {
        runs.reduce(0) { $0 + $1.plannedWaterMl }
    }

    private var totalSeconds: Int {
        runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }
    }

    private var maxPressureTenths: Int {
        SequenceSafetyInspector.maxPressureTenthsBar(in: proposal.after)
    }

    private var modeLabel: String {
        switch proposal.after.mode {
        case .autoPour:
            return strings.bi("自动多段手冲", "Auto Multi-Pour")
        case .customGroup:
            return strings.bi("自定义组合序列", "Custom Group Sequence")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Fixed alarm-red (#D9413C/#CF403D) channeling warning banner whenever > 2.0 bar detected
            if proposal.hasHighPressureChannelingRisk {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(theme.alarm)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("高压通道效应警示（> 2.0 bar）", "High-Pressure Channeling Risk (> 2.0 bar)"))
                            .hoyiTypography(.caption, weightOverride: 700)
                            .foregroundStyle(theme.alarm)
                        Text(strings.bi(
                            "序列含最高 \(String(format: "%.1f", Double(maxPressureTenths) / 10.0)) bar 非流速压力段，手冲粉床易发生通道效应与飞溅，请在编辑器中核对压力设置。",
                            "Includes non-flow stage up to \(String(format: "%.1f", Double(maxPressureTenths) / 10.0)) bar. Review pressure in the editor before saving."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticAlarm, cornerRadius: 10, photoWallpaper: photoWallpaper)
                .accessibilityIdentifier("ai_sequence_high_pressure_warning")
            }

            SequenceTimelinePreviewView(document: proposal.after, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 112)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)

            HStack(spacing: 10) {
                Text(modeLabel)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.tokens.waterFlow.color)
                Text("\(runs.count)\(strings.bi("轮", " runs")) · \(totalWaterMl) mL · ~\(totalSeconds)s")
                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
                Spacer(minLength: 0)
                Text("rev #\(proposal.expectedRevision)")
                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            if let note = proposal.after.brewNote, !note.isEmpty {
                Text(note)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Brew Review Diff Subview

private struct AiBrewReviewProposalBodyView: View {
    let proposal: DomainBrewReviewProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var diffItems: [AiFieldDiffItem] {
        var rows: [AiFieldDiffItem] = []
        let before = proposal.before
        let after = proposal.after

        func appendIfChanged(_ id: String, label: String, old: String, new: String) {
            if old != new && !(old.isEmpty && new.isEmpty) {
                rows.append(AiFieldDiffItem(
                    id: id,
                    label: label,
                    before: old.isEmpty ? nil : old,
                    after: new.isEmpty ? strings.bi("（清空）", "(cleared)") : new
                ))
            }
        }

        if before.rating != after.rating {
            rows.append(AiFieldDiffItem(
                id: "rating",
                label: strings.bi("评分", "Rating"),
                before: before.rating.map { "\($0)/5" },
                after: after.rating.map { "\($0)/5" } ?? strings.bi("（清除评分）", "(cleared)")
            ))
        }
        appendIfChanged("grind", label: strings.bi("研磨度", "Grind"), old: before.grind, new: after.grind)
        appendIfChanged("taste", label: strings.bi("风味与口感", "Taste"), old: before.taste, new: after.taste)
        appendIfChanged("expectation", label: strings.bi("曲线预期", "Expectation"), old: before.curveExpectation, new: after.curveExpectation)
        appendIfChanged("nextAdjustment", label: strings.bi("下一杯调整", "Next Adjustment"), old: before.nextAdjustment, new: after.nextAdjustment)
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if diffItems.isEmpty {
                Text(strings.bi("复盘内容与当前笔记一致。", "Proposed notes match the current entry."))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
            } else {
                ForEach(diffItems) { row in
                    AiDiffLineView(item: row)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiDiffLineView: View {
    let item: AiFieldDiffItem

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.label)
                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)
            if let before = item.before, !before.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(before)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .strikethrough(true, color: theme.muted)
                        .lineLimit(2)
                    Text("→")
                        .hoyiTypography(.caption, weightOverride: 700)
                        .foregroundStyle(theme.pressure)
                    Text(item.after)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(item.after)
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
