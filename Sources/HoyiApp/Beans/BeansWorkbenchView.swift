import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Responsive bean inventory & Today Bean Menu workbench (`BEANS` tab).
/// - Two-pane (`layout.twoPaneAllowed`, >= 840pt) on wide landscape; single-pane stack otherwise.
/// - Displays resting/peak/decline/storage phase badges and per-cup cost badges from `BeanMetadataStore`.
/// - Supports delayed dose preparation (`deductOnBrew`) without deducting stock upfront.
struct BeansWorkbenchView: View {
    let store: AppShellStore
    let layout: TaskLayoutDecision

    @State private var selectedBatchId: String?
    @State private var todayMenuMode: Bool = false
    @State private var showArchived: Bool = false
    @State private var showingNarrowDetail: Bool = false
    @State private var showingAddSheet: Bool = false
    @State private var adjustingBalance: BatchBalance?
    @State private var editingMetadataBalance: BatchBalance?
    @State private var editingDefaultDoseBalance: BatchBalance?
    @State private var preparingDoseBalance: BatchBalance?
    @State private var showingSignatureEditor: Bool = false
    @State private var showingCurationSheet: Bool = false
    @State private var showingFullTodayMenuSheet: Bool = false
    @State private var signatureDraft: String = ""
    @State private var doseDraftGrams: String = "18"
    @State private var doseDraftBatchId: String?
    @State private var pendingRevertShotId: String?
    @State private var pendingDeleteBalance: BatchBalance?
    @State private var actionError: String?
    @State private var statusNotice: String?
    @State private var isBusy: Bool = false
    @State private var actionHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings
    @Environment(\.openURL) private var openURL

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var todayEpochDay: Int64 {
        BeanCalendarDay.todayEpochDay()
    }

    private var hiddenCount: Int {
        store.beanBalances.filter { isArchivedOrEmpty($0) }.count
    }

    private var visibleBalances: [BatchBalance] {
        let menu = store.todayMenuSnapshot
        let filtered = store.beanBalances.filter { balance in
            let batchId = balance.batch.id
            let status = resolvedStorageStatus(for: batchId)
            let isHold = status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
            let isExplicitlyShownHold = (status == BeanMetadataStore.statusFrozen
                || status == BeanMetadataStore.statusTransit
                || status == BeanMetadataStore.statusChilled)
                && menu.shownHoldBatchIds.contains(batchId)
                && balance.balanceMg > 0
                && status != BeanMetadataStore.statusDone
            let archivedOrEmpty = isArchivedOrEmpty(balance)

            if todayMenuMode {
                if menu.hiddenBatchIds.contains(batchId) {
                    return false
                }
                // Explicitly shown hold batches (e.g. FROZEN with archived=true) remain visible
                // on Today Bean Menu as long as they still have positive stock and are not DONE.
                if isExplicitlyShownHold {
                    return true
                }
                if isHold {
                    return false
                }
                if archivedOrEmpty && !showArchived {
                    return false
                }
                return true
            }
            if archivedOrEmpty && !showArchived {
                return false
            }
            return true
        }
        return filtered.sorted { lhs, rhs in
            let lhsPinned = store.beanMetadataSnapshot.beans[lhs.batch.bean.id]?.pinned == true
            let rhsPinned = store.beanMetadataSnapshot.beans[rhs.batch.bean.id]?.pinned == true
            if lhsPinned != rhsPinned {
                return lhsPinned
            }
            let lhsName = displayName(for: lhs.batch)
            let rhsName = displayName(for: rhs.batch)
            if lhsName != rhsName {
                return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
            }
            return lhs.batch.id < rhs.batch.id
        }
    }

    private var holdBalancesInMenu: [BatchBalance] {
        store.beanBalances.filter { balance in
            let status = resolvedStorageStatus(for: balance.batch.id)
            return status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
        }
    }

    private var selectedBalance: BatchBalance? {
        if let selectedBatchId,
           let match = store.beanBalances.first(where: { $0.batch.id == selectedBatchId }) {
            return match
        }
        return visibleBalances.first ?? store.beanBalances.first
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar.hoyiTypeBoundary()

            if layout.compactHome {
                if store.pendingBeanLifecycleUndo != nil {
                    feedbackBanners.hoyiTypeBoundary()
                }
                compactStripBar.hoyiTypeBoundary()
            } else {
                feedbackBanners.hoyiTypeBoundary()
                preparedDoseBanner.hoyiTypeBoundary()
                if todayMenuMode {
                    todayMenuCurationBar.hoyiTypeBoundary()
                }
            }

            contentArea.hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.softImpact, trigger: actionHapticTrigger)
        .task(id: selectedBalance?.batch.id) {
            syncDoseDraftIfNeeded()
        }
        .sheet(isPresented: $showingFullTodayMenuSheet) {
            TodayBeanMenuSheetView(
                store: store,
                decision: layout,
                onBrewPrepared: {
                    store.selectDestination(.brew)
                }
            )
            .todayMenuPagePresentationSizing()
        }
        .sheet(isPresented: $showingCurationSheet) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        feedbackBanners.hoyiTypeBoundary()
                        preparedDoseBanner.hoyiTypeBoundary()
                        todayMenuCurationBar.hoyiTypeBoundary()
                    }
                    .padding(12)
                }
                .background(theme.page)
                .navigationTitle(strings("today_menu_manage_title"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(strings("today_menu_manage_done")) {
                            showingCurationSheet = false
                        }
                        .frame(minWidth: 48, minHeight: 48)
                    }
                }
            }
        }
        .sheet(isPresented: $showingAddSheet) {
            AddBeanBatchSheet(store: store) { createdBatchId in
                selectedBatchId = createdBatchId
                statusNotice = strings.bi("已添加豆子批次", "Bean batch added")
                actionError = nil
            }
        }
        .sheet(item: $adjustingBalance) { balance in
            AdjustBeanStockSheet(store: store, balance: balance) {
                statusNotice = strings.bi("库存已更新并记入流水", "Stock adjusted and recorded")
                actionError = nil
            }
        }
        .sheet(item: $editingMetadataBalance) { balance in
            EditBeanMetadataSheet(store: store, balance: balance) {
                statusNotice = strings.bi("豆子档案已保存", "Bean profile saved")
                actionError = nil
            }
        }
        .sheet(item: $editingDefaultDoseBalance) { balance in
            DefaultBeanDoseEditorSheet(store: store, balance: balance) {
                statusNotice = strings.bi("默认萃取粉量已保存", "Default dose saved")
                actionError = nil
            }
        }
        .sheet(item: $preparingDoseBalance) { balance in
            PrepareBeanDoseSheet(store: store, balance: balance) {
                statusNotice = strings("dose_saved")
                actionError = nil
            }
        }
        .confirmationDialog(
            strings("history_revert_bean_title"),
            isPresented: Binding(
                get: { pendingRevertShotId != nil },
                set: { if !$0 { pendingRevertShotId = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(strings("history_revert_bean_confirm"), role: .destructive) {
                if let shotId = pendingRevertShotId {
                    Task { await performRevert(shotId: shotId) }
                }
                pendingRevertShotId = nil
            }
            Button(strings("beans_cancel"), role: .cancel) {
                pendingRevertShotId = nil
            }
        } message: {
            Text(strings("history_revert_bean_message"))
        }
        .confirmationDialog(
            strings.bi("删除豆子批次？", "Delete bean batch?"),
            isPresented: Binding(
                get: { pendingDeleteBalance != nil },
                set: { if !$0 { pendingDeleteBalance = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(strings.bi("删除批次", "Delete Batch"), role: .destructive) {
                if let target = pendingDeleteBalance {
                    Task { await performSoftDelete(balance: target) }
                }
                pendingDeleteBalance = nil
            }
            .accessibilityIdentifier("beans_delete_confirm_button")
            Button(strings("beans_cancel"), role: .cancel) {
                pendingDeleteBalance = nil
            }
        } message: {
            if let target = pendingDeleteBalance {
                Text(strings.bi(
                    "「\(displayName(for: target.batch))」将从豆仓与默认豆列表中隐藏，历史萃取记录与库存流水完整保留，删除后 6 秒内可立即撤销。",
                    "\(displayName(for: target.batch)) will be hidden from your inventory and default bean list while preserving brew history and ledger. You can undo within 6 seconds."
                ))
            }
        }
    }

    // MARK: - Top Header

    private var activeInventoryBatchesForSummary: [BatchBalance] {
        store.beanBalances.filter { balance in
            let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(batchMeta)
            let disabled = batchMeta?.archived == true
                || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
            return !disabled && balance.balanceMg > 0
        }
    }

    private var inventoryCupSummaryText: String? {
        guard let summary = store.beanInventoryCupSummary else { return nil }
        let activeBatches = activeInventoryBatchesForSummary
        let activeBeanCount = max(1, Set(activeBatches.map(\.batch.bean.id)).count)
        let totalGrams = "\(BeanQuantity.formatGrams(activeBatches.reduce(Int64(0)) { $0 + max(0, $1.balanceMg) })) g"
        if summary.isLessThanOneCup {
            return strings.format("inventory_visual_summary_less_than_one_cup", activeBeanCount, totalGrams)
        }
        if summary.totalRemainingCups == 1 {
            return strings.format("inventory_visual_summary_with_one_cup", activeBeanCount, totalGrams, 1)
        }
        return strings.format("inventory_visual_summary_with_cups", activeBeanCount, totalGrams, summary.totalRemainingCups)
    }

    private var headerBar: some View {
        let showHeading = layout.navigation == .rail
        let cupSummary = inventoryCupSummaryText
        return HStack(spacing: 10) {
            if showHeading {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings("ui_beans"))
                        .hoyiTypography(layout.compactHome ? .section : .title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    if todayMenuMode {
                        Text(store.todayMenuSnapshot.barSignature)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    } else if let cupSummary {
                        Text(cupSummary)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityIdentifier("beans_inventory_cup_summary")
                    }
                }
            } else if todayMenuMode {
                Text(store.todayMenuSnapshot.barSignature)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            } else if let cupSummary {
                Text(cupSummary)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                    .accessibilityIdentifier("beans_inventory_cup_summary")
            }

            Spacer(minLength: 8)

            Button {
                actionHapticTrigger &+= 1
                store.openAiWorkbench()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .semibold))
                    if layout.twoPaneAllowed {
                        Text(strings.bi("问 HOYI.AI", "Ask HOYI.AI"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, layout.twoPaneAllowed ? 12 : 0)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .capsule))
            .accessibilityLabel(strings.bi("问 HOYI.AI", "Ask HOYI.AI"))
            .accessibilityIdentifier("beans_open_ai_button")

            Button {
                todayMenuMode.toggle()
                actionHapticTrigger &+= 1
                if todayMenuMode {
                    signatureDraft = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.barSignature
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: todayMenuMode ? "menucard.fill" : "menucard")
                        .font(.system(size: 14, weight: .medium))
                    Text(strings("today_menu_title"))
                        .hoyiTypography(.caption, weightOverride: todayMenuMode ? 700 : 500, singleLine: true)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(todayMenuMode ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
            .accessibilityAddTraits(todayMenuMode ? .isSelected : [])
            .accessibilityIdentifier("beans_today_menu_toggle")

            Button {
                showingAddSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .bold))
                    if layout.twoPaneAllowed || !layout.compactHome {
                        Text(strings.bi("入库", "Add"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .capsule))
            .accessibilityLabel(strings("beans_add"))
            .accessibilityIdentifier("beans_add_batch_button")
        }
        .padding(.horizontal, CGFloat(layout.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 8)
        .hoyiChromeMaterial(photoWallpaper: isPhotoWallpaper, backdropActive: store.pageBackgroundConfig.isBackdropActive)
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    // MARK: - Inline Feedback & Prepared Dose Banners

    @ViewBuilder
    private var feedbackBanners: some View {
        if let undoItem = store.pendingBeanLifecycleUndo {
            HStack(spacing: 10) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primary)
                Text(store.language == .chinese ? undoItem.actionLabelZh : undoItem.actionLabelEn)
                    .hoyiTypography(.auxiliary, weightOverride: 550)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    actionHapticTrigger &+= 1
                    Task { await performUndoBeanLifecycle() }
                } label: {
                    Text(strings.bi("撤销", "Undo"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .capsule))
                .disabled(isBusy)
                .accessibilityIdentifier("beans_lifecycle_undo_button")

                Button {
                    store.dismissPendingBeanLifecycleUndo()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .background(isPhotoWallpaper ? theme.surface.opacity(0.95) : theme.surface)
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider()
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("beans_lifecycle_undo_banner")
        } else if let actionError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.alarm)
                Text(actionError)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    self.actionError = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.ink)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .background(theme.warningSurface)
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider(colorOverride: theme.warningBorder)
            }
        } else if let statusNotice {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.success)
                Text(statusNotice)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button {
                    self.statusNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .background(isPhotoWallpaper ? theme.surface.opacity(0.95) : theme.surface)
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider()
            }
        }
    }

    @ViewBuilder
    private var preparedDoseBanner: some View {
        if let dose = store.beanPreparationState {
            HStack(spacing: 10) {
                Image(systemName: "cup.and.saucer.fill")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(theme.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi(
                        "已备豆：\(dose.beanName) · \(BeanQuantity.formatGrams(dose.amountMg)) g",
                        "Prepared: \(dose.beanName) · \(BeanQuantity.formatGrams(dose.amountMg)) g"
                    ))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)

                    if let shotId = dose.shotId {
                        Text(strings.bi(
                            "已关联萃取 \(shotId.prefix(8)) · 待结算",
                            "Linked to shot \(shotId.prefix(8)) · settling"
                        ))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                    } else {
                        Text(strings.bi(
                            "未扣减库存 · 完成有效萃取后自动扣减",
                            "Deferred deduction · deducted after a real extraction"
                        ))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    actionHapticTrigger &+= 1
                    Task { await clearPreparedDose() }
                } label: {
                    Text(strings.bi("清除", "Clear"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
                .disabled(isBusy)
                .accessibilityIdentifier("beans_clear_prepared_button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(theme.selected.opacity(isPhotoWallpaper ? 0.96 : 1.0))
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider()
            }
        }
    }

    /// Compact single-line strip used on short landscape heights (e.g. 956×440pt)
    /// so banners/curation controls never compress the list or detail pane.
    @ViewBuilder
    private var compactStripBar: some View {
        let hasNotice = actionError != nil || statusNotice != nil
        let hasDose = store.beanPreparationState != nil
        if hasNotice || hasDose || todayMenuMode {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    if let actionError {
                        Button {
                            self.actionError = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.alarm)
                                Text(actionError)
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule(style: .continuous).fill(theme.warningSurface))
                            .overlay(Capsule(style: .continuous).strokeBorder(theme.warningBorder, lineWidth: 1))
                        }
                        .buttonStyle(.hoyiChrome)
                    } else if let statusNotice {
                        Button {
                            self.statusNotice = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.success)
                                Text(statusNotice)
                                    .lineLimit(1)
                            }
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .capsule))
                    }

                    if let dose = store.beanPreparationState {
                        Button {
                            actionHapticTrigger &+= 1
                            Task { await clearPreparedDose() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "cup.and.saucer.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.primary)
                                Text("\(dose.beanName) · \(BeanQuantity.formatGrams(dose.amountMg))g")
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.alarm)
                            }
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiTinted(shape: .capsule))
                        .disabled(isBusy)
                        .accessibilityIdentifier("beans_clear_prepared_button")
                    }

                    if todayMenuMode {
                        Button {
                            signatureDraft = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.barSignature
                            showingSignatureEditor = true
                            showingCurationSheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12, weight: .medium))
                                Text(strings.bi(
                                    "在架 \(visibleBalances.count) · 管理",
                                    "On Menu \(visibleBalances.count) · Manage"
                                ))
                                .lineLimit(1)
                            }
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .capsule))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }
            .hoyiChromeMaterial(photoWallpaper: isPhotoWallpaper, backdropActive: store.pageBackgroundConfig.isBackdropActive)
            .overlay(alignment: .bottom) {
                HoyiHairlineDivider()
            }
        }
    }

    // MARK: - Today Menu Curation Bar

    private var todayMenuCurationBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(strings.format("today_menu_on_shelf_count", visibleBalances.count))
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer()
                Button {
                    actionHapticTrigger &+= 1
                    showingFullTodayMenuSheet = true
                } label: {
                    HStack(spacing: 5) {
                        TodayMenuBeanCardIcon(color: theme.ink, size: 15)
                        Text(strings.bi("全屏豆单", "Full Menu"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
                .accessibilityIdentifier("beans_open_today_menu_sheet_button")

                Button {
                    if !showingSignatureEditor {
                        signatureDraft = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.barSignature
                    }
                    showingSignatureEditor.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pencil")
                            .font(.system(size: 12, weight: .medium))
                        Text(strings.bi("吧台署名", "Bar Sign"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
            }

            // Persisted front-card grind toggle (`today_bean_menu/show_card_grind`)
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language))
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                    Text(HoyiV010Strings.string("today_menu_manage_show_card_grind_desc", language: strings.language))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Toggle(
                    HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language),
                    isOn: Binding(
                        get: { store.todayMenuShowCardGrind },
                        set: { nextValue in
                            Task { await store.updateTodayMenuShowCardGrind(nextValue) }
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(StudioMonochromeToggleStyle())
                .accessibilityLabel(HoyiV010Strings.string("today_menu_manage_show_card_grind", language: strings.language))
                .accessibilityIdentifier("beans_today_menu_show_card_grind_toggle")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)

            if showingSignatureEditor {
                HStack(spacing: 8) {
                    TextField(strings("today_menu_manage_signature_label"), text: $signatureDraft)
                        .textFieldStyle(.plain)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                        .onChange(of: signatureDraft) { _, newValue in
                            let capped = capUTF16(newValue, maxUnits: TodayBeanMenuStore.maxSignatureChars)
                            if capped != newValue {
                                signatureDraft = capped
                            }
                        }

                    Text("\(signatureDraft.utf16.count)/\(TodayBeanMenuStore.maxSignatureChars)")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()

                    Button {
                        Task { await saveBarSignature() }
                    } label: {
                        Text(strings("today_menu_manage_done"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiPrimary(shape: .capsule))
                    .disabled(isBusy)
                }
            }

            if !store.todayMenuSnapshot.hiddenBatchIds.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(strings.bi("已隐藏：", "Hidden:"))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                        ForEach(store.beanBalances.filter { store.todayMenuSnapshot.hiddenBatchIds.contains($0.batch.id) }, id: \.batch.id) { hidden in
                            Button {
                                Task { await toggleHidden(batchId: hidden.batch.id) }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(displayName(for: hidden.batch))
                                        .lineLimit(1)
                                    Image(systemName: "eye")
                                        .font(.system(size: 12, weight: .medium))
                                }
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiSubtle(shape: .capsule))
                        }
                    }
                }
            }

            if !holdBalancesInMenu.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(strings.format(
                            "today_menu_manage_hold_section_shown",
                            holdBalancesInMenu.count,
                            store.todayMenuSnapshot.shownHoldBatchIds.count
                        ))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        ForEach(holdBalancesInMenu, id: \.batch.id) { hold in
                            let shown = store.todayMenuSnapshot.shownHoldBatchIds.contains(hold.batch.id)
                            Button {
                                Task { await toggleHold(batchId: hold.batch.id) }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 12, weight: .medium))
                                    Text(displayName(for: hold.batch))
                                        .lineLimit(1)
                                }
                                .hoyiTypography(.caption, weightOverride: shown ? 700 : 500, singleLine: true)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(shown ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        }
                    }
                }
            }
        }
        .padding(.horizontal, CGFloat(layout.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 8)
        .hoyiChromeMaterial(photoWallpaper: isPhotoWallpaper, backdropActive: store.pageBackgroundConfig.isBackdropActive)
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    // MARK: - Responsive Two-Pane / Single-Pane Content

    @ViewBuilder
    private var contentArea: some View {
        if store.beanBalances.isEmpty {
            emptyState
        } else if layout.twoPaneAllowed {
            let masterWidth: CGFloat = layout.compactHome
                ? CGFloat(HoyiDesignMetrics.compactMasterPaneWidthPt)
                : CGFloat(HoyiDesignMetrics.masterPaneWidthPt)
            HStack(alignment: .top, spacing: layout.compactHome ? 12 : 16) {
                listPane
                    .hoyiTypeBoundary()
                    .frame(width: masterWidth)
                detailPane
                    .hoyiTypeBoundary()
                    .frame(maxWidth: .infinity)
            }
            .padding(CGFloat(layout.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if showingNarrowDetail, selectedBalance != nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        showingNarrowDetail = false
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 14, weight: .medium))
                            Text(strings("beans_back_to_list"))
                                .hoyiTypography(.action, weightOverride: 500)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))

                    detailPane.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
        } else {
            ScrollView {
                listPane
                    .hoyiTypeBoundary()
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                    .hoyiReadableContentWidth(enabled: true)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "leaf")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(theme.muted)
            Text(strings("beans_empty"))
                .hoyiTypography(.section, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(strings("beans_empty_hint"))
                .hoyiTypography(.body)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
            Button {
                showingAddSheet = true
            } label: {
                Text(strings("beans_add"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .padding(.horizontal, 24)
                    .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .capsule))
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List Pane

    private var listAppearanceIdentity: String {
        "beans|\(todayMenuMode)|\(store.todayMenuShowCardGrind)|\(theme.isDark)|\(theme.isStudio)|\(theme.appearance.palette.rawValue)|\(store.language.rawValue)|\(store.fontSize.rawValue)"
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            if layout.twoPaneAllowed {
                ScrollView {
                    listRows
                }
                .id(listAppearanceIdentity)
            } else {
                listRows
            }
        }
    }

    private var listRows: some View {
        VStack(spacing: todayMenuMode ? 10 : 8) {
            if visibleBalances.isEmpty {
                VStack(spacing: 10) {
                    if !todayMenuMode && hiddenCount > 0 && !showArchived {
                        Image(systemName: "archivebox")
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(theme.muted)
                        Text(strings.bi("所有豆子均已归档", "All beans are archived"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "当前没有在库活跃豆子，你可以查看已归档批次或入库新豆。",
                            "No active beans in stock right now. Show archived batches or add a new batch."
                        ))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .multilineTextAlignment(.center)
                        Button {
                            showArchived = true
                        } label: {
                            Text(strings.format("beans_archived_toggle_show", hiddenCount))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .padding(.horizontal, 16)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiTinted(shape: .capsule))
                        .accessibilityIdentifier("beans_show_archived_empty_button")
                    } else {
                        Text(todayMenuMode ? strings("today_menu_empty_title") : strings("beans_empty"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        if todayMenuMode {
                            Text(strings("today_menu_empty_subtitle"))
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity)
                .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
            }

            if todayMenuMode {
                let menuEntries = Array(visibleBalances.enumerated()).map { (index: $0.offset, balance: $0.element, key: "menu-\($0.element.batch.id)-\(listAppearanceIdentity)") }
                let anyHasGrind = visibleBalances.contains { balance in
                    let meta = store.beanMetadataSnapshot.beans[balance.batch.bean.id]
                    return store.evaluateGrindRecommendation(
                        for: balance.batch.bean.id,
                        brewStyleCode: meta?.brewStyle,
                        defaultCurveId: meta?.defaultCurveId,
                        lastGrind: meta?.lastGrind
                    ).recommendation != nil
                }
                ForEach(menuEntries, id: \.key) { entry in
                    todayMenuBeanCard(
                        entry.balance,
                        index: entry.index,
                        anyVisibleCardHasGrind: anyHasGrind
                    )
                }
            } else {
                let listEntries = visibleBalances.map { (balance: $0, key: "list-\($0.batch.id)-\(listAppearanceIdentity)") }
                ForEach(listEntries, id: \.key) { entry in
                    batchRowCard(entry.balance)
                }
            }

            if hiddenCount > 0 && !(visibleBalances.isEmpty && !todayMenuMode && !showArchived) {
                Button {
                    showArchived.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showArchived ? "chevron.up" : "archivebox")
                            .font(.system(size: 13, weight: .medium))
                        Text(showArchived
                            ? strings("beans_archived_toggle_hide")
                            : strings.format("beans_archived_toggle_show", hiddenCount))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }
        }
        .id(listAppearanceIdentity)
    }

    private func batchRowCard(_ balance: BatchBalance) -> some View {
        let isSelected = layout.twoPaneAllowed && selectedBalance?.batch.id == balance.batch.id
        let beanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id]
        let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id]
        let phase = BeanMetadataStore.beanPhase(
            batch: balance.batch,
            beanMeta: beanMeta,
            batchMeta: batchMeta,
            todayEpochDay: todayEpochDay
        )
        let cost = BeanMetadataStore.beanCost(
            batch: balance.batch,
            beanMeta: beanMeta,
            batchMeta: batchMeta
        )
        let isPrepared = store.beanPreparationState?.batchId == balance.batch.id
        let showDefaultBadge = store.isDefaultBeanBatchBadgeVisible(for: balance)
        let estimate = store.cupEstimate(for: balance)
        let isLowCup = estimate?.isLessThanOneCup == true
        let warmGold = theme.tokens.warmGold.color
        let subtitleParts = [beanMeta?.roaster, beanMeta?.country, beanMeta?.process]
            .compactMap { $0 }
            .filter { !$0.isEmpty }

        return Button {
            selectedBatchId = balance.batch.id
            if !layout.twoPaneAllowed {
                showingNarrowDetail = true
            }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if beanMeta?.pinned == true {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.primary)
                    }
                    Text(displayName(for: balance.batch))
                        .hoyiTypography(.action, weightOverride: isSelected ? 700 : 500)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    if showDefaultBadge {
                        Text(strings("default_bean_badge"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.onPrimary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.primary))
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityIdentifier("beans_row_default_badge_\(balance.batch.id)")
                    }
                    Spacer(minLength: 4)
                    Text("\(BeanQuantity.formatGrams(balance.balanceMg)) g")
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(isLowCup ? warmGold : (balance.balanceMg > 0 ? theme.ink : theme.muted))
                    if !layout.twoPaneAllowed {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.muted)
                    }
                }

                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    BeanPhaseBadgePill(phase: phase)
                    if let estimate, balance.balanceMg > 0 {
                        if estimate.isLessThanOneCup {
                            badgePill(text: strings.bi("不足 1 杯", "<1 cup"), tint: warmGold)
                        } else {
                            let cupUnit = strings(estimate.useSingularUnit ? "bean_detail_cup_unit_singular" : "bean_detail_cup_unit")
                            badgePill(
                                text: strings.bi("约 \(estimate.remainingCups) \(cupUnit)", "~\(estimate.remainingCups) \(cupUnit)"),
                                tint: theme.muted
                            )
                        }
                    }
                    if let costText = formatPerCupCostBadge(cost) {
                        badgePill(text: costText, tint: theme.muted)
                    }
                    if isPrepared {
                        badgePill(text: strings.bi("已备豆", "Prepared"), tint: theme.primary)
                    }
                    Spacer(minLength: 0)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .hoyiSurface(isSelected ? .selectedCard : .card, photoWallpaper: isPhotoWallpaper)
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.cardRadius))
        .accessibilityIdentifier("beans_row_\(balance.batch.id)")
    }

    // MARK: - Studio Morandi Today Bean Menu Card

    private struct MorandiGlaze {
        let start: Color
        let end: Color
    }

    private func morandiGlaze(at index: Int) -> MorandiGlaze {
        let light: [(UInt32, UInt32)] = [
            (0xC7D6B6, 0xB4C6A3), // Sage
            (0xE8C4C6, 0xD9AEB3), // Dusty Rose
            (0xE6D4BC, 0xD6BFA2), // Warm Oat
            (0xBACDE3, 0xA3B9D4), // Mist Blue
            (0xCEC7E3, 0xB9B0D3), // Smoke Lavender
        ]
        let dark: [(UInt32, UInt32)] = [
            (0x364938, 0x29382B), // Nocturnal Sage
            (0x583A42, 0x432B31), // Nocturnal Dusty Rose
            (0x544635, 0x3F3427), // Nocturnal Warm Oat
            (0x354960, 0x273749), // Nocturnal Mist Blue
            (0x463E5E, 0x342E47), // Nocturnal Smoke Lavender
        ]
        let palette = theme.isDark ? dark : light
        let pair = palette[index % palette.count]
        return MorandiGlaze(
            start: morandiColor(hex: pair.0),
            end: morandiColor(hex: pair.1)
        )
    }

    private func morandiColor(hex: UInt32) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: 1.0)
    }

    private func isLastCup(balance: BatchBalance, beanMeta: BeanMetadata?) -> Bool {
        guard balance.balanceMg > 0 else { return false }
        let doseMg = (beanMeta?.defaultDoseMg).flatMap { $0 > 0 ? $0 : nil } ?? 18_000
        return balance.balanceMg < doseMg * 2
    }

    private func todayMenuDotMatrixBadge(phase: BeanPhaseInfo, index: Int) -> String {
        if let days = phase.daysSinceRoast, days >= 0 {
            let capped = min(days, 999)
            return capped < 10 ? "D+0\(capped)" : "D+\(capped)"
        }
        let oneBased = min(max(index + 1, 1), 99)
        return oneBased < 10 ? "0\(oneBased)" : "\(oneBased)"
    }

    /// Maps roast level label or Agtron score to 1...6 filled segments; returns nil when absent.
    private func roastSegmentCount(roastLevel: String, agtron: Int?) -> Int? {
        let normalized = roastLevel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !normalized.isEmpty {
            if normalized.contains("极浅") || normalized.contains("extra light") || normalized.contains("nordic") { return 1 }
            if normalized.contains("中浅") || normalized.contains("light-medium") || normalized.contains("light medium") || normalized.contains("medium-light") { return 3 }
            if normalized.contains("浅") || normalized.contains("light") { return 2 }
            if normalized.contains("中深") || normalized.contains("medium-dark") || normalized.contains("medium dark") { return 5 }
            if normalized.contains("深") || normalized.contains("dark") || normalized.contains("french") || normalized.contains("italian") { return 6 }
            if normalized.contains("中") || normalized.contains("medium") || normalized.contains("omni") || normalized.contains("全能") { return 4 }
        }
        if let agtron, agtron > 0 {
            switch agtron {
            case 80...: return 1
            case 70..<80: return 2
            case 62..<70: return 3
            case 52..<62: return 4
            case 42..<52: return 5
            default: return 6
            }
        }
        return nil
    }

    private func todayMenuBeanCard(
        _ balance: BatchBalance,
        index: Int,
        anyVisibleCardHasGrind: Bool = false
    ) -> some View {
        let isSelected = layout.twoPaneAllowed && selectedBalance?.batch.id == balance.batch.id
        let beanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id]
        let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id]
        let phase = BeanMetadataStore.beanPhase(
            batch: balance.batch,
            beanMeta: beanMeta,
            batchMeta: batchMeta,
            todayEpochDay: todayEpochDay
        )
        let grindEval = store.evaluateGrindRecommendation(
            for: balance.batch.bean.id,
            brewStyleCode: beanMeta?.brewStyle,
            defaultCurveId: beanMeta?.defaultCurveId,
            lastGrind: beanMeta?.lastGrind
        )
        let grindVisibility = TodayBeanMenuPresentation.cardGrindRowVisibility(
            showCardGrind: store.todayMenuShowCardGrind,
            hasGrind: grindEval.recommendation != nil,
            isWideHorizontalLayout: false,
            anyVisibleCardHasGrind: anyVisibleCardHasGrind
        )
        let defaultCurveName = resolvedCurveDisplayName(for: beanMeta?.defaultCurveId)
        let isPrepared = store.beanPreparationState?.batchId == balance.batch.id
        let lastCup = isLastCup(balance: balance, beanMeta: beanMeta)
        let glaze = morandiGlaze(at: index)
        let coverInk: Color = theme.isDark
            ? Color(.sRGB, red: 0.94, green: 0.94, blue: 0.95, opacity: 1)
            : Color(.sRGB, red: 0.11, green: 0.11, blue: 0.13, opacity: 1)
        let badgeText = todayMenuDotMatrixBadge(phase: phase, index: index)
        let subtitleParts = [beanMeta?.roaster, beanMeta?.country, beanMeta?.process]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let roastSegments = roastSegmentCount(
            roastLevel: beanMeta?.roastLevel ?? "",
            agtron: beanMeta?.agtron
        )
        let roastLabel = [beanMeta?.roastLevel, beanMeta?.agtron.map { "#\($0)" }]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let flavorText = (beanMeta?.flavorNotes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cardShape = RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)

        return Button {
            selectedBatchId = balance.batch.id
            if !layout.twoPaneAllowed {
                showingNarrowDetail = true
            }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // Top ~38% muted Morandi glaze band
                HStack(alignment: .center, spacing: 8) {
                    StudioDotMatrixView(
                        text: badgeText,
                        dotStep: 2.7,
                        dotRadius: 1.15,
                        onColor: coverInk,
                        offColor: coverInk.opacity(theme.isDark ? 0.18 : 0.14),
                        showOffDots: true,
                        fallbackRole: .action,
                        fallbackWeight: 700,
                        fallbackColor: coverInk,
                        accessibilityLabelText: badgeText
                    )

                    Spacer(minLength: 6)

                    if lastCup {
                        Text(strings.bi("最后一杯", "Last Cup"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.isDark ? Color(red: 0.10, green: 0.10, blue: 0.10) : .white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.isDark ? theme.preheatAmber : coverInk.opacity(0.84))
                            )
                    } else if isPrepared {
                        Text(strings.bi("已备豆", "Prepared"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(coverInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(coverInk.opacity(theme.isDark ? 0.18 : 0.12))
                            )
                    } else {
                        todayMenuPhaseTag(phase: phase, coverInk: coverInk)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [glaze.start, glaze.end],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

                // Bottom ~62% tasting surface (strictly hides empty metadata fields)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        if beanMeta?.pinned == true {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(theme.primary)
                        }
                        Text(displayName(for: balance.batch))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        if store.isDefaultBeanBatchBadgeVisible(for: balance) {
                            Text(strings("default_bean_badge"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.onPrimary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.primary))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Spacer(minLength: 4)
                        if !layout.twoPaneAllowed {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.muted)
                        }
                    }

                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }

                    if let roastSegments {
                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                ForEach(1...6, id: \.self) { step in
                                    Capsule(style: .continuous)
                                        .fill(step <= roastSegments
                                            ? (theme.isStudio ? theme.ink : theme.coffee)
                                            : theme.border.opacity(theme.isDark ? 0.55 : 0.45))
                                        .frame(width: 14, height: 4)
                                }
                            }
                            if !roastLabel.isEmpty {
                                Text(roastLabel)
                                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.top, 2)
                    }

                    if !flavorText.isEmpty {
                        Text(flavorText)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .lineLimit(2)
                    }

                    if let defaultCurveName, !defaultCurveName.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform.path")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(theme.muted)
                            Text(defaultCurveName)
                                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                    }

                    TodayMenuCardGrindRow(
                        visibility: grindVisibility,
                        recommendationText: grindEval.recommendation?.displayText,
                        language: strings.language
                    )
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
            }
            .clipShape(cardShape)
            .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
            .overlay(
                cardShape.strokeBorder(
                    isSelected ? theme.primary.opacity(0.85) : Color.clear,
                    lineWidth: isSelected ? 1.5 : 0
                )
            )
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.groupedCardRadius))
        .accessibilityIdentifier("beans_row_\(balance.batch.id)")
    }

    @ViewBuilder
    private func todayMenuPhaseTag(phase: BeanPhaseInfo, coverInk: Color) -> some View {
        let label: String? = {
            switch phase.phase {
            case .resting:
                if let days = phase.daysSinceRoast {
                    return strings.format("bean_v3_phase_resting_short", days)
                }
                return strings.bi("养豆期", "Resting")
            case .peak: return strings("bean_v3_phase_peak_short")
            case .decline: return strings("bean_v3_phase_decline_short")
            case .frozen: return strings("bean_v3_phase_frozen")
            case .chilled: return strings("bean_v3_phase_chilled")
            case .transit: return strings("bean_v3_status_transit")
            case .done, .unknown: return nil
            }
        }()
        if let label, !label.isEmpty {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .foregroundStyle(coverInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(coverInk.opacity(theme.isDark ? 0.16 : 0.10))
                )
        }
    }

    // MARK: - Detail Pane (3-Layer Bento)

    @ViewBuilder
    private var detailPane: some View {
        if let balance = selectedBalance {
            let beanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id] ?? BeanMetadata()
            let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id] ?? BatchMetadata()
            let phase = BeanMetadataStore.beanPhase(
                batch: balance.batch,
                beanMeta: beanMeta,
                batchMeta: batchMeta,
                todayEpochDay: todayEpochDay
            )
            let estimate = store.cupEstimate(for: balance)
            let cost = BeanMetadataStore.beanCost(
                batch: balance.batch,
                beanMeta: beanMeta,
                batchMeta: batchMeta,
                doseMg: estimate?.doseMg ?? parsedDoseDraftMg
            )
            let isHiddenInMenu = store.todayMenuSnapshot.hiddenBatchIds.contains(balance.batch.id)
            let status = resolvedStorageStatus(for: balance.batch.id)
            let isHold = status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
            let isHoldShown = store.todayMenuSnapshot.shownHoldBatchIds.contains(balance.batch.id)
            let isDisabledBatch = batchMeta.archived
                || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
            let headerSubtitleParts = [
                beanMeta.flavorNotes,
                beanMeta.roaster,
                beanMeta.agtron.map { "Agtron #\($0)" },
            ]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            let headerSubtitle = headerSubtitleParts.isEmpty ? nil : headerSubtitleParts.joined(separator: " · ")
            let detailGrindEval = store.evaluateGrindRecommendation(
                for: balance.batch.bean.id,
                brewStyleCode: beanMeta.brewStyle,
                defaultCurveId: beanMeta.defaultCurveId,
                lastGrind: beanMeta.lastGrind
            )
            let detailDefaultCurveName = resolvedCurveDisplayName(for: beanMeta.defaultCurveId)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    BeanDetailBentoHeader(
                        displayName: displayName(for: balance.batch),
                        subtitle: headerSubtitle,
                        phase: phase,
                        isDefaultBean: store.defaultBeanConfig?.beanId == balance.batch.bean.id,
                        isLessThanOneCup: estimate?.isLessThanOneCup == true,
                        isArchived: batchMeta.archived,
                        compact: layout.compactHome || !layout.twoPaneAllowed,
                        onEdit: { editingMetadataBalance = balance }
                    )
                    .hoyiTypeBoundary()

                    // Bento Card 1: Dual 5×7 dot-matrix remaining stock & estimated cups + 6pt bar
                    BeanCupMatrixCard(
                        balance: balance,
                        estimate: estimate,
                        perCupCostText: formatPerCupCostBadge(cost),
                        compact: layout.compactHome || !layout.twoPaneAllowed,
                        photoWallpaper: isPhotoWallpaper
                    )
                    .hoyiTypeBoundary()

                    // Bento Card 2: Merged freshness progress bar + 3-col aligned dates grid + Reference Grind
                    BeanFreshnessCard(
                        batch: balance.batch,
                        beanMeta: beanMeta,
                        batchMeta: batchMeta,
                        phase: phase,
                        compact: layout.compactHome || !layout.twoPaneAllowed,
                        photoWallpaper: isPhotoWallpaper,
                        grindEvaluation: detailGrindEval,
                        defaultCurveName: detailDefaultCurveName
                    )
                    .hoyiTypeBoundary()

                    // Bento Card 2.5 (CoffeeHub v1): Synced RoastSee Fusion lab measurement,
                    // Kaffelogic Nano 7 home-roast summary, and same-device BeanHub deep link.
                    let syncedLab = store.latestCoffeeHubMeasurement(
                        forBatchId: balance.batch.id,
                        beanId: balance.batch.bean.id
                    )
                    let syncedRoast = store.latestCoffeeHubRoast(
                        forBatchId: balance.batch.id,
                        beanId: balance.batch.bean.id
                    )
                    if syncedLab != nil
                        || syncedRoast != nil
                        || store.hasCoffeeHubLotMetadata(forBatchId: balance.batch.id)
                        || store.canOpenBeanHubApp {
                        BeanCoffeeHubLabRoastCard(
                            batchId: balance.batch.id,
                            measurement: syncedLab,
                            roast: syncedRoast,
                            photoWallpaper: isPhotoWallpaper,
                            onOpenInBeanHub: {
                                actionHapticTrigger &+= 1
                                if let deepLink = store.beanHubDeepLinkURL(forBatchId: balance.batch.id) {
                                    openURL(deepLink)
                                }
                            }
                        )
                    }

                    // Bento Card 3: Studio monochrome default bean control + tail-preserving ledger (`VStack`)
                    BeanDefaultAndLedgerCard(
                        store: store,
                        balance: balance,
                        isDisabledBatch: isDisabledBatch,
                        photoWallpaper: isPhotoWallpaper,
                        isBusy: isBusy,
                        onToggleDefault: { enabled in
                            actionHapticTrigger &+= 1
                            Task { await setDefaultBean(for: balance, enabled: enabled) }
                        },
                        onEditDefaultDose: {
                            editingDefaultDoseBalance = balance
                        },
                        onRevertShot: { shotId in
                            pendingRevertShotId = shotId
                        }
                    )
                    .hoyiTypeBoundary()

                    // Quick 1-tap Prepare Dose + Adjust Stock + Menu & Notes Card
                    BeanDetailDoseAndActionsCard(
                        store: store,
                        balance: balance,
                        doseDraftGrams: $doseDraftGrams,
                        canPrepareDose: canPrepareDose(balance),
                        isBusy: isBusy,
                        isHiddenInMenu: isHiddenInMenu,
                        isHold: isHold,
                        isHoldShown: isHoldShown,
                        isFinishedOrArchived: batchMeta.archived || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame,
                        brewNotes: beanMeta.brewNotes,
                        remark: batchMeta.remark,
                        photoWallpaper: isPhotoWallpaper,
                        onPrepareDose: {
                            actionHapticTrigger &+= 1
                            Task { await prepareDose(for: balance) }
                        },
                        onOpenPrepareSheet: {
                            preparingDoseBalance = balance
                        },
                        onOpenAdjustStock: {
                            adjustingBalance = balance
                        },
                        onToggleHiddenInMenu: {
                            Task { await toggleHidden(batchId: balance.batch.id) }
                        },
                        onToggleHoldInMenu: {
                            Task { await toggleHold(batchId: balance.batch.id) }
                        },
                        onMarkDoneOrRestore: {
                            actionHapticTrigger &+= 1
                            let isFinished = batchMeta.archived || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                            Task { await performMarkDoneOrRestore(balance: balance, restore: isFinished) }
                        },
                        onRequestDeleteBatch: {
                            pendingDeleteBalance = balance
                        }
                    )
                    .hoyiTypeBoundary()
                }
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Subviews & Formatting

    private func badgePill(text: String, tint: Color) -> some View {
        Text(text)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.22 : 0.12)))
    }

    private func displayName(for batch: BeanBatch) -> String {
        let custom = store.beanMetadataSnapshot.beans[batch.bean.id]?.displayName ?? ""
        return custom.isEmpty ? batch.bean.name : custom
    }

    private func resolvedCurveDisplayName(for rawCurveId: String?) -> String? {
        guard let rawCurveId else { return nil }
        let trimmed = rawCurveId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let item = store.allCurveLibraryItems.first(where: { $0.id == trimmed }) {
            return CurveLibraryFilterPolicy.displayName(for: item, language: store.language)
        }
        if let spec = AdvancedCurveCatalog.template(for: trimmed) {
            return spec.name(localeIsZh: store.language == .chinese)
        }
        if let factory = store.factoryCurveCatalog?.curve(id: trimmed) {
            return factory.name
        }
        return nil
    }

    private func resolvedStorageStatus(for batchId: String) -> String {
        BeanMetadataStore.effectiveStorageStatus(store.beanMetadataSnapshot.batches[batchId])
    }

    private func isArchivedOrEmpty(_ balance: BatchBalance) -> Bool {
        let meta = store.beanMetadataSnapshot.batches[balance.batch.id]
        let status = BeanMetadataStore.effectiveStorageStatus(meta)
        return balance.balanceMg <= 0 || meta?.archived == true || status == BeanMetadataStore.statusDone
    }

    private var parsedDoseDraftMg: Int64? {
        try? BeanQuantity.parseGrams(doseDraftGrams)
    }

    private func canPrepareDose(_ balance: BatchBalance) -> Bool {
        guard let mg = parsedDoseDraftMg else { return false }
        return mg > 0 && mg <= balance.balanceMg
    }

    private func syncDoseDraftIfNeeded() {
        guard let balance = selectedBalance, doseDraftBatchId != balance.batch.id else { return }
        doseDraftBatchId = balance.batch.id
        if let defaultMg = store.beanMetadataSnapshot.beans[balance.batch.bean.id]?.defaultDoseMg, defaultMg > 0 {
            doseDraftGrams = BeanQuantity.formatGrams(defaultMg)
        } else {
            let fallback = min(18_000, max(1_000, balance.balanceMg))
            doseDraftGrams = balance.balanceMg > 0 ? BeanQuantity.formatGrams(fallback) : "18"
        }
    }

    private func formatPerCupCostBadge(_ cost: BeanCostInfo?) -> String? {
        guard let cost else { return nil }
        let symbol = currencySymbol(cost.currency)
        if let perCup = cost.costPerCupYuan {
            return String(format: "%@%.2f/%@", symbol, perCup, strings.bi("杯", "cup"))
        }
        return String(format: "%@%.2f/g", symbol, cost.pricePerGramYuan)
    }

    private func currencySymbol(_ currency: String) -> String {
        switch currency.uppercased() {
        case "CNY", "JPY": return "¥"
        case "USD": return "$"
        case "EUR": return "€"
        case "GBP": return "£"
        default: return "\(currency) "
        }
    }

    private func capUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var out = ""
        var used = 0
        for scalar in value.unicodeScalars {
            let cost = scalar.utf16.count
            if used + cost > maxUnits { break }
            out.unicodeScalars.append(scalar)
            used += cost
        }
        return out
    }

    // MARK: - Store Actions

    private func setDefaultBean(for balance: BatchBalance, enabled: Bool) async {
        isBusy = true
        defer { isBusy = false }
        do {
            if enabled {
                let metaDefault = store.beanMetadataSnapshot.beans[balance.batch.bean.id]?.defaultDoseMg
                let resolvedDose = DefaultBeanResolver.resolveDoseMg(
                    configuredDoseMg: parsedDoseDraftMg.flatMap { $0 > 0 ? $0 : nil } ?? metaDefault,
                    lastDoseMg: store.beanDoseLookup.resolveDose(
                        beanId: balance.batch.bean.id,
                        beanMeta: store.beanMetadataSnapshot.beans[balance.batch.bean.id]
                    ).doseMg
                )
                try await store.setDefaultBean(
                    beanId: balance.batch.bean.id,
                    preferredBatchId: balance.batch.id,
                    doseMg: resolvedDose
                )
                statusNotice = strings.bi("已设为默认萃取豆", "Set as default brew bean")
            } else {
                try await store.clearDefaultBean()
                statusNotice = strings.bi("已取消默认萃取豆", "Default brew bean cleared")
            }
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func prepareDose(for balance: BatchBalance) async {
        guard let doseMg = parsedDoseDraftMg, doseMg > 0 else {
            actionError = strings("beans_bad_quantity")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            _ = try await store.prepareBeanDose(batchId: balance.batch.id, doseMg: doseMg)
            actionError = nil
            statusNotice = strings("dose_saved")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func clearPreparedDose() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await store.clearPreparedBeanDose()
            actionError = nil
            statusNotice = strings.bi("已清除备豆意图", "Prepared dose cleared")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func toggleHidden(batchId: String) async {
        do {
            try await store.toggleTodayMenuHidden(batchId: batchId)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func toggleHold(batchId: String) async {
        do {
            try await store.toggleTodayMenuHold(batchId: batchId)
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func saveBarSignature() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await store.setTodayMenuSignature(signatureDraft)
            showingSignatureEditor = false
            actionError = nil
            statusNotice = strings.bi("吧台署名已保存", "Bar signature saved")
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performRevert(shotId: String) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try await store.revertSettledBeanShot(
                shotId: shotId,
                reason: strings("dose_revert_ledger_reason")
            )
            actionError = nil
            switch outcome {
            case .reverted:
                statusNotice = strings("history_revert_bean_done")
            case .alreadyReverted:
                statusNotice = strings("history_revert_bean_already")
            case .notEligible:
                actionError = strings("history_revert_bean_failed")
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performMarkDoneOrRestore(balance: BatchBalance, restore: Bool) async {
        isBusy = true
        defer { isBusy = false }
        let name = displayName(for: balance.batch)
        do {
            if restore {
                _ = try await store.restoreBeanBatch(batchId: balance.batch.id)
                statusNotice = strings.bi("已将「\(name)」恢复在库", "Restored \(name) to stock")
            } else {
                _ = try await store.markBeanBatchDone(batchId: balance.batch.id, displayName: name)
                statusNotice = nil
            }
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performSoftDelete(balance: BatchBalance) async {
        isBusy = true
        defer { isBusy = false }
        let name = displayName(for: balance.batch)
        do {
            _ = try await store.softDeleteBeanBatch(batchId: balance.batch.id, displayName: name)
            if selectedBatchId == balance.batch.id {
                selectedBatchId = nil
                showingNarrowDetail = false
            }
            statusNotice = nil
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func performUndoBeanLifecycle() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let restored = try await store.undoPendingBeanLifecycle()
            if restored {
                statusNotice = strings.bi("已撤销刚才的豆仓操作", "Bean action undone")
                actionError = nil
            }
        } catch {
            actionError = error.localizedDescription
        }
    }
}

extension BatchBalance: @retroactive Identifiable {
    public var id: String { batch.id }
}
