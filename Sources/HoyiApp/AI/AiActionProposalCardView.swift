import HoyiAI
import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Transcript card for all HOYI.AI action proposals:
/// - Editor drafts: Bean v3/v4, Curve Sequence, Brew Review (manual save in native editor).
/// - Direct-apply cards: Stock Adjust, Bean Mark Done / Restore, Default Bean, Next-Cup Prep,
///   Curve Rename/Category, Home Preset Slot A-D (1-tap confirm + inline lossless Undo).
/// - Destructive confirm cards: Bean Soft-Delete, Shot Cleanup, Curve/Sequence Delete
///   (optional multi-item selection + red confirmation dialog + inline lossless Undo).
struct AiActionProposalCardView: View {
    let item: AiDisplayedActionProposal
    var photoWallpaper: Bool = false
    let onOpenInEditor: () -> Void
    var onApplyDirect: ((Set<String>?) -> Void)? = nil
    var onUndoDirect: (() -> Void)? = nil
    var onDismissProposal: (() -> Void)? = nil

    @State private var selectedItemIds: Set<String> = []
    @State private var initializedSelection: Bool = false
    @State private var isConfirmingDanger: Bool = false

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var selectableIds: [String] {
        switch item.typedProposal {
        case .beanLifecycle(let p) where p.action == "delete" && p.items.count > 1:
            return p.items.map(\.batchId)
        case .shotCleanup(let p) where p.items.count > 1:
            return p.items.map(\.shotId)
        default:
            return []
        }
    }

    private var isMultiSelectable: Bool {
        selectableIds.count > 1
    }

    private var effectiveSelectedIds: Set<String> {
        initializedSelection ? selectedItemIds : Set(selectableIds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
            safetyCueRow
            proposalBodyContent.hoyiTypeBoundary()

            if let err = item.errorNotice, !err.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.alarm)
                        .padding(.top, 1)
                    Text(err)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticAlarm, cornerRadius: 10, photoWallpaper: photoWallpaper)
            }

            footerActionArea
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_action_proposal_card_\(item.id)")
        .onAppear {
            if !initializedSelection, !selectableIds.isEmpty {
                selectedItemIds = Set(selectableIds)
                initializedSelection = true
            }
        }
        .confirmationDialog(
            dangerDialogTitle,
            isPresented: $isConfirmingDanger,
            titleVisibility: .visible
        ) {
            Button(dangerConfirmButtonTitle, role: .destructive) {
                onApplyDirect?(isMultiSelectable ? effectiveSelectedIds : nil)
            }
            .accessibilityIdentifier("ai_action_proposal_danger_confirm_\(item.id)")
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(dangerDialogMessage)
        }
    }

    @ViewBuilder
    private var proposalBodyContent: some View {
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
        case .stockAdjust(let proposal):
            AiStockAdjustProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        case .beanLifecycle(let proposal):
            AiBeanLifecycleProposalBodyView(
                proposal: proposal,
                photoWallpaper: photoWallpaper,
                selectable: isMultiSelectable && item.status == .pending,
                selectedIds: effectiveSelectedIds,
                onToggleId: toggleSelectableId
            )
            .hoyiTypeBoundary()
        case .defaultBean(let proposal):
            AiDefaultBeanProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        case .beanPreparation(let proposal):
            AiBeanPreparationProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        case .shotCleanup(let proposal):
            AiShotCleanupProposalBodyView(
                proposal: proposal,
                photoWallpaper: photoWallpaper,
                selectable: isMultiSelectable && item.status == .pending,
                selectedIds: effectiveSelectedIds,
                onToggleId: toggleSelectableId
            )
            .hoyiTypeBoundary()
        case .curveMeta(let proposal):
            AiCurveMetaProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        case .curveDelete(let proposal):
            AiCurveDeleteProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        case .presetSlot(let proposal):
            AiPresetSlotProposalBodyView(proposal: proposal, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
        }
    }

    private func toggleSelectableId(_ targetId: String) {
        if !initializedSelection {
            selectedItemIds = Set(selectableIds)
            initializedSelection = true
        }
        if selectedItemIds.contains(targetId) {
            selectedItemIds.remove(targetId)
        } else {
            selectedItemIds.insert(targetId)
        }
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

    private var safetyCueRow: some View {
        HStack(spacing: 6) {
            Image(systemName: item.card.kind.isDangerConfirm ? "exclamationmark.shield.fill" : "hand.raised.fill")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(item.card.kind.isDangerConfirm ? theme.alarm : theme.muted)
            Text(safetyCueText)
                .hoyiTypography(.navBottomLabel, weightOverride: 550)
                .foregroundStyle(item.card.kind.isDangerConfirm ? theme.alarm : theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var safetyCueText: String {
        if item.card.kind.isDangerConfirm {
            return strings.bi("高风险操作 · 需你二次确认后才会执行，执行后可撤销", "Destructive action · Requires explicit confirmation · Undoable")
        }
        if item.card.kind.isLightweightDirectApply {
            return strings.bi("待你确认 · 点击确认后立即生效并支持一键撤销", "Awaiting confirmation · Applies on tap with 1-tap Undo")
        }
        return strings.bi("不直写 · 不控机 · 需在原生编辑器中由你手动保存", "Draft only · No direct write · Manual Save required")
    }

    private var domainIconName: String {
        switch item.typedProposal {
        case .bean: return "leaf.fill"
        case .sequence: return "list.bullet.rectangle.portrait"
        case .brewReview: return "square.and.pencil"
        case .stockAdjust: return "scalemass.fill"
        case .beanLifecycle(let p):
            switch p.action {
            case "delete": return "trash.fill"
            case "restore": return "arrow.uturn.backward.circle.fill"
            default: return "checkmark.seal.fill"
            }
        case .defaultBean: return "star.circle.fill"
        case .beanPreparation: return "cup.and.saucer.fill"
        case .shotCleanup: return "trash.circle.fill"
        case .curveMeta: return "tag.fill"
        case .curveDelete: return "trash.fill"
        case .presetSlot: return "square.grid.2x2.fill"
        }
    }

    private var domainAccentColor: Color {
        if item.card.kind.isDangerConfirm {
            return theme.alarm
        }
        switch item.typedProposal {
        case .bean, .stockAdjust, .beanLifecycle, .defaultBean, .beanPreparation:
            return theme.success
        case .sequence, .curveMeta, .presetSlot:
            return theme.tokens.waterFlow.color
        case .brewReview:
            return theme.pressure
        case .shotCleanup, .curveDelete:
            return theme.alarm
        }
    }

    private var domainCategoryTitle: String {
        switch item.typedProposal {
        case .bean(let proposal):
            switch proposal.operation {
            case "create_bean_batch": return strings.bi("新建豆款批次草稿", "New Bean Batch Draft")
            case "add_batch_to_bean": return strings.bi("追加豆款批次草稿", "Add Batch to Bean Draft")
            case "update_bean_flavor": return strings.bi("更新豆款风味草稿", "Update Bean Flavor Draft")
            default: return strings.bi("编辑豆款与批次档案草稿", "Edit Bean Profile Draft")
            }
        case .sequence(let proposal):
            switch proposal.operation {
            case "replace": return strings.bi("修改编排序列草稿", "Update Sequence Draft")
            case "copy_from_preset": return strings.bi("基于预设派生序列草稿", "Copy Preset Sequence Draft")
            default: return strings.bi("新建编排序列草稿", "New Sequence Draft")
            }
        case .brewReview:
            return strings.bi("冲煮复盘笔记草稿", "Brew Review Notes Draft")
        case .stockAdjust:
            return strings.bi("校准豆仓余量", "Adjust Bean Stock")
        case .beanLifecycle(let p):
            switch p.action {
            case "mark_done": return strings.bi("标记豆子喝完", "Mark Beans Finished")
            case "restore": return strings.bi("恢复豆子在库", "Restore Beans to Stock")
            default: return strings.bi("删除豆子批次", "Delete Bean Batches")
            }
        case .defaultBean(let p):
            return p.clear
                ? strings.bi("取消默认萃取豆", "Clear Default Bean")
                : strings.bi("设置默认萃取豆", "Set Default Bean")
        case .beanPreparation(let p):
            return p.clear
                ? strings.bi("清除下一杯备豆", "Clear Prepared Dose")
                : strings.bi("准备下一杯豆量", "Prepare Next-Cup Dose")
        case .shotCleanup:
            return strings.bi("清理萃取历史记录", "Clean Up Extraction History")
        case .curveMeta:
            return strings.bi("更新曲线名称与分类", "Rename / Categorize Curve")
        case .curveDelete(let p):
            return p.isSequence
                ? strings.bi("删除自定义编排序列", "Delete Custom Sequence")
                : strings.bi("删除自定义曲线", "Delete Custom Curve")
        case .presetSlot:
            return strings.bi("调整首页快捷槽位", "Update Home Preset Slot")
        }
    }

    private var primaryHeadline: String {
        switch item.typedProposal {
        case .bean(let p):
            return p.beanName
        case .sequence(let p):
            return p.after.name
        case .brewReview(let p):
            if let bean = p.after.beanName, !bean.isEmpty {
                return strings.bi("单杯复盘 · \(bean)", "Shot Review · \(bean)")
            }
            return strings.bi("单杯复盘笔记", "Shot Review Notes")
        case .stockAdjust(let p):
            if p.items.count == 1, let first = p.items.first {
                return "\(first.beanName) · \(BeanQuantity.formatGrams(first.currentMg))g → \(BeanQuantity.formatGrams(first.targetMg))g"
            }
            return strings.bi("共调整 \(p.items.count) 个豆子批次", "Adjust \(p.items.count) bean batches")
        case .beanLifecycle(let p):
            if p.items.count == 1, let first = p.items.first {
                return first.beanName
            }
            return strings.bi("涉及 \(p.items.count) 个豆子批次", "\(p.items.count) bean batches")
        case .defaultBean(let p):
            if p.clear {
                return strings.bi("清除当前默认豆（\(p.previousBeanName ?? "")）", "Clear default (\(p.previousBeanName ?? ""))")
            }
            let doseText = p.doseMg.map { " · \(BeanQuantity.formatGrams($0)) g" } ?? ""
            return "\(p.beanName ?? "")\(doseText)"
        case .beanPreparation(let p):
            if p.clear {
                return strings.bi("清除备豆（\(p.previousBeanName ?? "")）", "Clear prepared (\(p.previousBeanName ?? ""))")
            }
            let doseText = p.doseMg.map { " · \(BeanQuantity.formatGrams($0)) g" } ?? ""
            return "\(p.beanName ?? "")\(doseText)"
        case .shotCleanup(let p):
            if p.items.count == 1, let first = p.items.first {
                return first.curveName
            }
            return strings.bi("共清理 \(p.items.count) 条萃取记录", "Remove \(p.items.count) extraction records")
        case .curveMeta(let p):
            return "\(p.beforeName) → \(p.afterName)"
        case .curveDelete(let p):
            return p.name
        case .presetSlot(let p):
            let slotLabel = (try? PresetSlots.label(slot: p.slot)) ?? "\(p.slot)"
            if let afterName = p.afterCurveName {
                return strings.bi("槽位 \(slotLabel) → \(afterName)", "Slot \(slotLabel) → \(afterName)")
            }
            return strings.bi("清空首页槽位 \(slotLabel)", "Clear Home Slot \(slotLabel)")
        }
    }

    private var openButtonTitle: String {
        switch item.typedProposal {
        case .bean: return strings.bi("在豆仓编辑器中打开确认", "Open in Bean Editor to Confirm")
        case .sequence: return strings.bi("在序列编辑器中打开确认", "Open in Sequence Editor to Confirm")
        case .brewReview: return strings.bi("在复盘编辑器中打开确认", "Open in Review Editor to Confirm")
        default: return directConfirmButtonTitle
        }
    }

    private var directConfirmButtonTitle: String {
        if isMultiSelectable {
            let count = effectiveSelectedIds.count
            switch item.typedProposal {
            case .beanLifecycle:
                return strings.bi("删除所选（\(count) 项）", "Delete Selected (\(count))")
            case .shotCleanup:
                return strings.bi("清理所选（\(count) 条）", "Clean Up Selected (\(count))")
            default:
                break
            }
        }
        switch item.typedProposal {
        case .stockAdjust: return strings.bi("确认校准余量", "Apply Stock Adjustment")
        case .beanLifecycle(let p):
            switch p.action {
            case "mark_done": return strings.bi("确认标记喝完", "Mark Finished")
            case "restore": return strings.bi("确认恢复在库", "Restore to Stock")
            default: return strings.bi("确认删除批次", "Delete Batch")
            }
        case .defaultBean(let p):
            return p.clear ? strings.bi("确认取消默认豆", "Clear Default Bean") : strings.bi("确认设为默认豆", "Set Default Bean")
        case .beanPreparation(let p):
            return p.clear ? strings.bi("确认清除备豆", "Clear Prepared Dose") : strings.bi("确认备豆", "Prepare Dose")
        case .shotCleanup: return strings.bi("确认清理记录", "Clean Up Shots")
        case .curveMeta: return strings.bi("确认更新曲线信息", "Save Curve Details")
        case .curveDelete: return strings.bi("确认删除", "Delete")
        case .presetSlot: return strings.bi("确认更新槽位", "Update Slot")
        default: return strings.bi("确认执行", "Confirm")
        }
    }

    private var dangerDialogTitle: String {
        switch item.typedProposal {
        case .beanLifecycle: return strings.bi("确认删除所选豆子批次？", "Delete selected bean batches?")
        case .shotCleanup: return strings.bi("确认清理所选萃取记录？", "Remove selected extraction records?")
        case .curveDelete(let p):
            return p.isSequence
                ? strings.bi("确认删除自定义序列？", "Delete custom sequence?")
                : strings.bi("确认删除自定义曲线？", "Delete custom curve?")
        default: return strings.bi("确认执行此操作？", "Confirm action?")
        }
    }

    private var dangerConfirmButtonTitle: String {
        if isMultiSelectable {
            return strings.bi("确认执行（\(effectiveSelectedIds.count) 项）", "Confirm (\(effectiveSelectedIds.count))")
        }
        return strings.bi("确认删除", "Confirm Delete")
    }

    private var dangerDialogMessage: String {
        switch item.typedProposal {
        case .beanLifecycle:
            return strings.bi("批次将从豆仓与默认豆列表隐藏，历史萃取与库存流水完整保留，执行后可点击卡片上的「撤销」恢复。", "Batches will be hidden while keeping brew history and ledger intact. You can tap Undo on this card afterwards.")
        case .shotCleanup:
            return strings.bi("所选萃取记录将被移出历史列表，如勾选退豆将同步退还库存；执行后可在卡片上点击「撤销」无损恢复。", "Selected shots will be removed from history (refunding beans if enabled). You can tap Undo on this card to restore losslessly.")
        case .curveDelete(let p):
            let slotHint = p.affectedSlots.isEmpty
                ? ""
                : strings.bi("（将同时解绑首页槽位 \(p.affectedSlots.compactMap { try? PresetSlots.label(slot: $0) }.joined(separator: "、"))）", " (unbinding Home slot(s) \(p.affectedSlots.compactMap { try? PresetSlots.label(slot: $0) }.joined(separator: ", ")))")
            return strings.bi("「\(p.name)」将被软删除\(slotHint)，历史记录名称仍保留，执行后可在卡片上点击「撤销」恢复。", "\(p.name) will be soft-deleted\(slotHint). Tap Undo on this card to restore.")
        default:
            return ""
        }
    }

    @ViewBuilder
    private var statusPill: some View {
        switch item.status {
        case .pending:
            pillLabel(strings.bi("待确认", "Pending"), color: domainAccentColor)
        case .saved:
            pillLabel(strings.bi("已生效", "Applied"), color: theme.success)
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

    @ViewBuilder
    private var footerActionArea: some View {
        switch item.status {
        case .pending:
            if item.card.kind.isDangerConfirm {
                HStack(spacing: 8) {
                    Button {
                        isConfirmingDanger = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 13, weight: .semibold))
                            Text(directConfirmButtonTitle)
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: true, shape: .rounded(theme.innerCellRadius)))
                    .disabled(isMultiSelectable && effectiveSelectedIds.isEmpty)
                    .accessibilityIdentifier("ai_action_proposal_apply_\(item.id)")

                    if let onDismissProposal {
                        dismissButton(action: onDismissProposal)
                    }
                }
            } else if item.card.kind.isLightweightDirectApply {
                HStack(spacing: 8) {
                    Button {
                        onApplyDirect?(nil)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 14, weight: .semibold))
                            Text(directConfirmButtonTitle)
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("ai_action_proposal_apply_\(item.id)")

                    if let onDismissProposal {
                        dismissButton(action: onDismissProposal)
                    }
                }
            } else {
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
                        dismissButton(action: onDismissProposal)
                    }
                }
            }

        case .saved:
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.success)
                    Text(item.card.kind.supportsInlineUndo
                        ? strings.bi("已按你的确认执行生效。", "Applied as confirmed.")
                        : strings.bi("已由你在原生编辑器中手动保存。", "Manually saved by you in the native editor."))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.success)
                }
                Spacer(minLength: 4)
                if item.canUndo, let onUndoDirect {
                    Button(action: onUndoDirect) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward")
                                .font(.system(size: 12, weight: .semibold))
                            Text(strings.bi("撤销", "Undo"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
                    .accessibilityIdentifier("ai_action_proposal_undo_\(item.id)")
                }
            }
            .padding(.top, 2)

        case .undone:
            HStack(spacing: 6) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.muted)
                Text(strings.bi("已撤销此操作并恢复原状态。", "Action undone and previous state restored."))
                    .hoyiTypography(.caption, weightOverride: 550)
                    .foregroundStyle(theme.muted)
            }
            .padding(.top, 2)

        case .stale:
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "clock.badge.exclamationmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 1)
                Text(strings.bi(
                    "此建议已过期（原数据已更新、配置已切换或已恢复备份），请向 HOYI.AI 重新生成。",
                    "This proposal expired because underlying data, profile, or backup changed. Ask HOYI.AI to generate a new one."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning, cornerRadius: 10, photoWallpaper: photoWallpaper)

        case .cancelled:
            Text(strings.bi("你已放弃此操作建议。", "You dismissed this proposal."))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
        }
    }

    private func dismissButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(strings.bi("放弃", "Dismiss"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .padding(.horizontal, 12)
                .hoyiTouchTarget()
        }
        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier("ai_action_proposal_dismiss_\(item.id)")
    }
}

// MARK: - V2 Direct-Apply & Destructive Body Subviews (Strict Shallow Trees)

private struct AiStockAdjustProposalBodyView: View {
    let proposal: DomainStockAdjustProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(proposal.items, id: \.batchId) { item in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.beanName)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text("\(BeanQuantity.formatGrams(item.currentMg))g → \(BeanQuantity.formatGrams(item.targetMg))g")
                            .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                            .foregroundStyle(item.deltaMg >= 0 ? theme.success : theme.pressure)
                    }
                    HStack(spacing: 6) {
                        Text(item.reason)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(2)
                        if item.markDone {
                            Spacer(minLength: 4)
                            Text(strings.bi("同时标记喝完", "+ Mark Finished"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.preheatAmber)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiBeanLifecycleProposalBodyView: View {
    let proposal: DomainBeanLifecycleProposal
    let photoWallpaper: Bool
    let selectable: Bool
    let selectedIds: Set<String>
    let onToggleId: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(proposal.items, id: \.batchId) { item in
                let isSelected = selectedIds.contains(item.batchId)
                HStack(alignment: .center, spacing: 8) {
                    if selectable {
                        Button {
                            onToggleId(item.batchId)
                        } label: {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? theme.alarm : theme.muted)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiChrome)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.beanName)
                                .hoyiTypography(.auxiliary, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            if item.isDefaultBean {
                                Text(strings.bi("默认豆", "Default"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(theme.preheatAmber)
                            }
                        }
                        Text(itemDetailLine(item))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
            }
            if proposal.action == "mark_done" && proposal.zeroRemaining {
                Text(strings.bi("标记喝完时将把剩余克数通过流水归零并归档。", "Remaining grams will be zeroed via ledger and archived."))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func itemDetailLine(_ item: DomainBeanLifecycleItem) -> String {
        let balance = "\(BeanQuantity.formatGrams(item.balanceMg)) g"
        if item.shotCount > 0 {
            return strings.bi("余量 \(balance) · 关联 \(item.shotCount) 次萃取记录", "Balance \(balance) · \(item.shotCount) linked shots")
        }
        return strings.bi("当前余量 \(balance)", "Current balance \(balance)")
    }
}

private struct AiDefaultBeanProposalBodyView: View {
    let proposal: DomainDefaultBeanProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let prev = proposal.previousBeanName {
                AiDiffLineView(item: AiFieldDiffItem(
                    id: "default_bean",
                    label: strings.bi("默认萃取豆", "Default Bean"),
                    before: prev,
                    after: proposal.clear ? strings.bi("（已取消）", "(cleared)") : (proposal.beanName ?? "")
                ))
            } else if let next = proposal.beanName {
                AiDiffLineView(item: AiFieldDiffItem(
                    id: "default_bean",
                    label: strings.bi("默认萃取豆", "Default Bean"),
                    before: nil,
                    after: next
                ))
            }
            if !proposal.clear, let doseMg = proposal.doseMg {
                AiDiffLineView(item: AiFieldDiffItem(
                    id: "default_dose",
                    label: strings.bi("默认萃取粉量", "Default Dose"),
                    before: proposal.previousDoseMg.map { "\(BeanQuantity.formatGrams($0)) g" },
                    after: "\(BeanQuantity.formatGrams(doseMg)) g"
                ))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiBeanPreparationProposalBodyView: View {
    let proposal: DomainBeanPreparationProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let beforeText: String? = proposal.previousBeanName.map { name in
                if let mg = proposal.previousDoseMg {
                    return "\(name) · \(BeanQuantity.formatGrams(mg)) g"
                }
                return name
            }
            let afterText: String = {
                if proposal.clear {
                    return strings.bi("（清除下一杯备豆）", "(clear next-cup prep)")
                }
                let name = proposal.beanName ?? ""
                let dose = proposal.doseMg.map { " · \(BeanQuantity.formatGrams($0)) g" } ?? ""
                return "\(name)\(dose)"
            }()
            AiDiffLineView(item: AiFieldDiffItem(
                id: "prep_dose",
                label: strings.bi("下一杯备豆计划", "Next-Cup Preparation"),
                before: beforeText,
                after: afterText
            ))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiShotCleanupProposalBodyView: View {
    let proposal: DomainShotCleanupProposal
    let photoWallpaper: Bool
    let selectable: Bool
    let selectedIds: Set<String>
    let onToggleId: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(proposal.items, id: \.shotId) { item in
                let isSelected = selectedIds.contains(item.shotId)
                HStack(alignment: .center, spacing: 8) {
                    if selectable {
                        Button {
                            onToggleId(item.shotId)
                        } label: {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(isSelected ? theme.alarm : theme.muted)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiChrome)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.curveName)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Text(shotSubtitle(item))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }

    private func shotSubtitle(_ item: DomainShotCleanupItem) -> String {
        var parts: [String] = []
        if let bean = item.beanName, !bean.isEmpty {
            parts.append(bean)
        }
        if item.revertBeans && item.refundableMg > 0 {
            parts.append(strings.bi("退豆 +\(BeanQuantity.formatGrams(item.refundableMg)) g", "Refund +\(BeanQuantity.formatGrams(item.refundableMg)) g"))
        }
        let date = Date(timeIntervalSince1970: Double(item.startedAtMs) / 1_000.0)
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        parts.append(formatter.string(from: date))
        return parts.joined(separator: " · ")
    }
}

private struct AiCurveMetaProposalBodyView: View {
    let proposal: DomainCurveMetaProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var preservedAdvancedStageCount: Int? {
        guard let doc = try? CustomCurveDocument.decode(proposal.expectedDocumentJSON),
              let adv = doc.advancedProfile else {
            return nil
        }
        return adv.stages.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let stageCount = preservedAdvancedStageCount {
                HStack(spacing: 6) {
                    Text(HoyiV010Strings.string("curve_badge_advanced_custom", language: strings.language))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.pressure)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(theme.pressure.opacity(theme.isDark ? 0.20 : 0.12)))
                    Text(strings.bi(
                        "完整保留全部 \(stageCount) 段高级参数",
                        "Preserves all \(stageCount) advanced stages"
                    ))
                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                }
            }
            if proposal.beforeName != proposal.afterName {
                AiDiffLineView(item: AiFieldDiffItem(
                    id: "curve_name",
                    label: strings.bi("曲线名称", "Curve Name"),
                    before: proposal.beforeName,
                    after: proposal.afterName
                ))
            }
            if proposal.beforeCategory != proposal.afterCategory {
                AiDiffLineView(item: AiFieldDiffItem(
                    id: "curve_category",
                    label: strings.bi("烘焙分类", "Category"),
                    before: proposal.beforeCategory ?? strings.bi("未分类", "Uncategorized"),
                    after: proposal.afterCategory ?? strings.bi("（清除分类）", "(cleared)")
                ))
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiCurveDeleteProposalBodyView: View {
    let proposal: DomainCurveDeleteProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(proposal.isSequence
                ? strings.bi("将软删除自定义序列「\(proposal.name)」。", "Soft-delete custom sequence \(proposal.name).")
                : strings.bi("将软删除自定义曲线「\(proposal.name)」。", "Soft-delete custom curve \(proposal.name)."))
                .hoyiTypography(.caption, weightOverride: 550)
                .foregroundStyle(theme.ink)
            if !proposal.affectedSlots.isEmpty {
                let labels = proposal.affectedSlots.compactMap { try? PresetSlots.label(slot: $0) }.joined(separator: "、")
                Text(strings.bi("受影响的首页快捷槽位：\(labels)（删除后自动解绑，撤销时一并恢复）", "Affected Home slots: \(labels) (restored on Undo)"))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.alarm)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

private struct AiPresetSlotProposalBodyView: View {
    let proposal: DomainPresetSlotProposal
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var bindsAdvancedPreset: Bool {
        proposal.afterCurveId.map(AdvancedCurveProfile.isPresetId) ?? false
    }

    var body: some View {
        let slotLabel = (try? PresetSlots.label(slot: proposal.slot)) ?? "\(proposal.slot)"
        VStack(alignment: .leading, spacing: 6) {
            if bindsAdvancedPreset {
                Text(HoyiV010Strings.string("curve_badge_advanced_preset", language: strings.language))
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.pressure)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule(style: .continuous).fill(theme.pressure.opacity(theme.isDark ? 0.20 : 0.12)))
            }
            AiDiffLineView(item: AiFieldDiffItem(
                id: "slot_\(proposal.slot)",
                label: strings.bi("首页快捷槽位 \(slotLabel)", "Home Preset Slot \(slotLabel)"),
                before: proposal.beforeCurveName ?? strings.bi("（空槽位）", "(empty)"),
                after: proposal.afterCurveName ?? strings.bi("（清空槽位）", "(clear slot)")
            ))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: photoWallpaper)
    }
}

// MARK: - Bean v3/v4 Diff Subview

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

        func addDiff(_ key: String, label: String, before: String?, after: String?, showClear: Bool = false) {
            let cleanBefore = before?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let cleanAfter = after?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if cleanBefore == cleanAfter { return }
            if cleanAfter.isEmpty {
                guard showClear && !cleanBefore.isEmpty else { return }
                rows.append(AiFieldDiffItem(
                    id: key,
                    label: label,
                    before: cleanBefore,
                    after: strings.bi("（清空）", "(cleared)")
                ))
                return
            }
            rows.append(AiFieldDiffItem(
                id: key,
                label: label,
                before: cleanBefore.isEmpty ? nil : cleanBefore,
                after: cleanAfter
            ))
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
            addDiff("beanName", label: strings.bi("豆名", "Bean Name"), before: base.beanName, after: proposal.beanName, showClear: false)
            addDiff("roaster", label: strings.bi("烘焙商", "Roaster"), before: base.roaster, after: proposal.roaster, showClear: true)
            addDiff("country", label: strings.bi("国家", "Country"), before: base.country, after: proposal.country, showClear: true)
            addDiff("region", label: strings.bi("产区", "Region"), before: base.region, after: proposal.region, showClear: true)
            addDiff("farm", label: strings.bi("庄园/处理厂", "Farm"), before: base.farm, after: proposal.farm, showClear: true)
            addDiff("process", label: strings.bi("处理法", "Process"), before: base.process, after: proposal.process, showClear: true)
            addDiff("variety", label: strings.bi("豆种", "Variety"), before: base.variety, after: proposal.variety, showClear: true)
            addDiff("altitude", label: strings.bi("海拔", "Altitude"), before: base.altitude, after: proposal.altitude, showClear: true)
            addDiff("roastLevel", label: strings.bi("烘焙度", "Roast Level"), before: base.roastLevel, after: proposal.roastLevel, showClear: true)
            addDiff("agtron", label: "Agtron", before: base.agtron.map(String.init), after: proposal.agtron.map(String.init), showClear: true)
            addDiff("restDays", label: strings.bi("养豆期", "Rest Days"), before: base.restDays.map { "\($0)d" }, after: proposal.restDays.map { "\($0)d" }, showClear: true)
            addDiff("peakDays", label: strings.bi("赏味期", "Peak Days"), before: base.peakDays.map { "\($0)d" }, after: proposal.peakDays.map { "\($0)d" }, showClear: true)
            addDiff("brewStyle", label: strings.bi("冲煮倾向", "Brew Style"), before: base.brewStyle, after: proposal.brewStyle, showClear: true)
            addDiff(
                "defaultDose",
                label: strings.bi("默认粉量", "Default Dose"),
                before: base.defaultDoseMg.map { "\(BeanQuantity.formatGrams($0)) g" },
                after: proposal.defaultDoseMg.map { "\(BeanQuantity.formatGrams($0)) g" },
                showClear: true
            )
            addDiff("lastGrind", label: strings.bi("上次研磨度", "Last Grind"), before: base.lastGrind, after: proposal.lastGrind, showClear: true)
            addDiff("rating", label: strings.bi("评分", "Rating"), before: base.rating.map { "\($0)/5" }, after: proposal.rating.map { "\($0)/5" }, showClear: true)
            addDiff("flavorNotes", label: strings.bi("风味描述", "Flavor Notes"), before: base.flavorNotes, after: proposal.flavorNotes, showClear: true)
            addDiff("brewNotes", label: strings.bi("冲煮笔记", "Brew Notes"), before: base.brewNotes, after: proposal.brewNotes, showClear: true)
            addDiff("lotCode", label: strings.bi("批次号", "Lot Code"), before: base.lotCode, after: proposal.lotCode, showClear: true)
            let beforePrice = base.priceCents.map { String(format: "%.2f %@", Double($0) / 100.0, base.currency) }
            let afterPrice = proposal.priceCents.map { String(format: "%.2f %@", Double($0) / 100.0, proposal.currency ?? BeanMetadataStore.defaultCurrency) }
            addDiff("price", label: strings.bi("价格", "Price"), before: beforePrice, after: afterPrice, showClear: true)
            addDiff("storageStatus", label: strings.bi("存放状态", "Storage Status"), before: localizedStorageStatus(base.storageStatus), after: proposal.storageStatus.map(localizedStorageStatus), showClear: false)
            addDiff("roastedOn", label: strings.bi("烘焙日期", "Roasted On"), before: base.roastedOn, after: proposal.roastedOn, showClear: true)
            addDiff("openedOn", label: strings.bi("开封日期", "Opened On"), before: base.openedOn, after: proposal.openedOn, showClear: true)
            addDiff("remark", label: strings.bi("批次备注", "Remark"), before: base.remark, after: proposal.remark, showClear: true)
            addDiff(
                "defaultCurveId",
                label: strings.bi("默认推荐曲线", "Default Curve"),
                before: formatCurveReference(base.defaultCurveId),
                after: formatCurveReference(proposal.defaultCurveId),
                showClear: true
            )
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
            addDiff("lastGrind", label: strings.bi("上次研磨度", "Last Grind"), before: nil, after: proposal.lastGrind)
            addDiff("roastedOn", label: strings.bi("烘焙日期", "Roasted On"), before: nil, after: proposal.roastedOn)
            addDiff("purchasedOn", label: strings.bi("购买日期", "Purchased On"), before: nil, after: proposal.purchasedOn)
            addDiff("openedOn", label: strings.bi("开封日期", "Opened On"), before: nil, after: proposal.openedOn)
            addDiff("remark", label: strings.bi("备注", "Remark"), before: nil, after: proposal.remark)
            addDiff("defaultCurveId", label: strings.bi("默认推荐曲线", "Default Curve"), before: nil, after: formatCurveReference(proposal.defaultCurveId))
        }
        return rows
    }

    private func formatCurveReference(_ rawId: String?) -> String? {
        guard let rawId else { return nil }
        let trimmed = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let spec = AdvancedCurveCatalog.template(for: trimmed) {
            let badge = HoyiV010Strings.string("curve_badge_advanced_preset", language: strings.language)
            return "\(spec.name(localeIsZh: strings.language == .chinese))（\(badge)）"
        }
        return trimmed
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
