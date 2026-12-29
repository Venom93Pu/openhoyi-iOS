import HoyiData
import HoyiPresentation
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
    @State private var showingSignatureEditor: Bool = false
    @State private var showingCurationSheet: Bool = false
    @State private var signatureDraft: String = ""
    @State private var doseDraftGrams: String = "18"
    @State private var doseDraftBatchId: String?
    @State private var pendingRevertShotId: String?
    @State private var actionError: String?
    @State private var statusNotice: String?
    @State private var isBusy: Bool = false
    @State private var actionHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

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
    }

    // MARK: - Top Header

    private var headerBar: some View {
        let showHeading = layout.navigation == .rail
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
                    }
                }
            } else if todayMenuMode {
                Text(store.todayMenuSnapshot.barSignature)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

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
        if let actionError {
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
        "beans|\(todayMenuMode)|\(theme.isDark)|\(theme.isStudio)|\(theme.appearance.palette.rawValue)|\(store.language.rawValue)|\(store.fontSize.rawValue)"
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
                VStack(spacing: 8) {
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
                .padding(16)
                .frame(maxWidth: .infinity)
                .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
            }

            if todayMenuMode {
                let menuEntries = Array(visibleBalances.enumerated()).map { (index: $0.offset, balance: $0.element, key: "menu-\($0.element.batch.id)-\(listAppearanceIdentity)") }
                if layout.twoPaneAllowed {
                    ForEach(menuEntries, id: \.key) { entry in
                        todayMenuBeanCard(entry.balance, index: entry.index)
                    }
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12)], spacing: 12) {
                        ForEach(menuEntries, id: \.key) { entry in
                            todayMenuBeanCard(entry.balance, index: entry.index)
                        }
                    }
                    .id("menu-grid-\(listAppearanceIdentity)")
                }
            } else {
                let listEntries = visibleBalances.map { (balance: $0, key: "list-\($0.batch.id)-\(listAppearanceIdentity)") }
                ForEach(listEntries, id: \.key) { entry in
                    batchRowCard(entry.balance)
                }
            }

            if hiddenCount > 0 {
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
                    Spacer(minLength: 4)
                    Text("\(BeanQuantity.formatGrams(balance.balanceMg)) g")
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(balance.balanceMg > 0 ? theme.ink : theme.muted)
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
                    phaseBadge(phase)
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

    private func todayMenuBeanCard(_ balance: BatchBalance, index: Int) -> some View {
        let isSelected = layout.twoPaneAllowed && selectedBalance?.batch.id == balance.batch.id
        let beanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id]
        let batchMeta = store.beanMetadataSnapshot.batches[balance.batch.id]
        let phase = BeanMetadataStore.beanPhase(
            batch: balance.batch,
            beanMeta: beanMeta,
            batchMeta: batchMeta,
            todayEpochDay: todayEpochDay
        )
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
            case .resting: return strings("bean_v3_phase_resting_short")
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

    // MARK: - Detail Pane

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
            let cost = BeanMetadataStore.beanCost(
                batch: balance.batch,
                beanMeta: beanMeta,
                batchMeta: batchMeta,
                doseMg: parsedDoseDraftMg
            )
            let isHiddenInMenu = store.todayMenuSnapshot.hiddenBatchIds.contains(balance.batch.id)
            let status = resolvedStorageStatus(for: balance.batch.id)
            let isHold = status == BeanMetadataStore.statusFrozen || status == BeanMetadataStore.statusTransit
            let isHoldShown = store.todayMenuSnapshot.shownHoldBatchIds.contains(balance.batch.id)
            let relatedShots = store.brewJournalEntries.values
                .filter { $0.notes.beanId == balance.batch.bean.id }
                .sorted { $0.observation.startedAtMs > $1.observation.startedAtMs }

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(displayName(for: balance.batch))
                                .hoyiTypography(layout.compactHome ? .section : .title, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            HStack(spacing: 6) {
                                phaseBadge(phase)
                                if let costText = formatPerCupCostBadge(cost) {
                                    badgePill(text: costText, tint: theme.primary)
                                }
                                if batchMeta.archived {
                                    badgePill(text: strings("beans_archived_badge"), tint: theme.muted)
                                }
                            }
                        }
                        Spacer(minLength: 8)
                        Text(strings.format("beans_balance", BeanQuantity.formatGrams(balance.balanceMg)))
                            .hoyiNumericReadout(.section, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                    }

                    // Key facts grid
                    let infoItems = detailFacts(batch: balance.batch, beanMeta: beanMeta, batchMeta: batchMeta, cost: cost)
                    if !infoItems.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                            ForEach(infoItems, id: \.0) { label, value in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(label)
                                        .hoyiTypography(.caption, singleLine: true)
                                        .foregroundStyle(theme.muted)
                                    Text(value)
                                        .hoyiTypography(.auxiliary, weightOverride: 500)
                                        .foregroundStyle(theme.ink)
                                        .monospacedDigit()
                                        .lineLimit(2)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                            }
                        }
                    }

                    if !beanMeta.flavorNotes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings("beans_flavor"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                            Text(beanMeta.flavorNotes)
                                .hoyiTypography(.body)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    // Delayed Dose Preparation Card
                    VStack(alignment: .leading, spacing: 10) {
                        Text(strings("dose_title"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)

                        HStack(spacing: 10) {
                            HStack(spacing: 6) {
                                TextField("18", text: $doseDraftGrams)
                                    .keyboardType(.decimalPad)
                                    .textFieldStyle(.plain)
                                    .hoyiNumericReadout(.action, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 68)
                                    .frame(minHeight: 48)
                                Text("g")
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(theme.muted)
                            }
                            .padding(.horizontal, 12)
                            .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

                            Button {
                                actionHapticTrigger &+= 1
                                Task { await prepareDose(for: balance) }
                            } label: {
                                Text(strings.bi("备豆", "Prepare Dose"))
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .frame(maxWidth: .infinity)
                                    .hoyiPrimaryTouchTarget()
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                            .disabled(!canPrepareDose(balance) || isBusy)
                            .accessibilityIdentifier("beans_prepare_dose_button")
                        }

                        if let mg = parsedDoseDraftMg, mg > 0 {
                            let projected = balance.balanceMg - mg
                            Text(strings.format(
                                "dose_balance_preview",
                                BeanQuantity.formatGrams(balance.balanceMg),
                                BeanQuantity.formatGrams(max(0, projected))
                            ))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(projected >= 0 ? theme.muted : theme.alarm)
                            .monospacedDigit()
                        }

                        HoyiInlineFooterNote(
                            text: strings.bi(
                                "不提前扣减库存，完成有效萃取后自动按实际粉量结算。",
                                strings("dose_subtitle")
                            )
                        )
                    }
                    .padding(12)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                    .hoyiTypeBoundary()

                    // Action Buttons Grid
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                        actionButton(
                            title: strings("beans_adjust"),
                            icon: "plus.forwardslash.minus"
                        ) {
                            adjustingBalance = balance
                        }
                        actionButton(
                            title: strings("bean_v3_edit_profile"),
                            icon: "slider.horizontal.3"
                        ) {
                            editingMetadataBalance = balance
                        }
                        actionButton(
                            title: isHiddenInMenu
                                ? strings.bi("今日豆单：显示", "Show on Menu")
                                : strings.bi("今日豆单：隐藏", "Hide on Menu"),
                            icon: isHiddenInMenu ? "eye" : "eye.slash"
                        ) {
                            Task { await toggleHidden(batchId: balance.batch.id) }
                        }
                        if isHold {
                            actionButton(
                                title: isHoldShown
                                    ? strings.bi("收起在途/冷冻", "Hide Hold Batch")
                                    : strings.bi("展示在途/冷冻", "Show Hold Batch"),
                                icon: "snowflake"
                            ) {
                                Task { await toggleHold(batchId: balance.batch.id) }
                            }
                        }
                    }
                    .hoyiTypeBoundary()

                    if !beanMeta.brewNotes.isEmpty || !batchMeta.remark.isEmpty {
                        HoyiHairlineDivider()
                        VStack(alignment: .leading, spacing: 6) {
                            Text(strings("bean_v3_brew_notes"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.muted)
                            if !beanMeta.brewNotes.isEmpty {
                                Text(beanMeta.brewNotes)
                                    .hoyiTypography(.auxiliary)
                                    .foregroundStyle(theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !batchMeta.remark.isEmpty {
                                Text(batchMeta.remark)
                                    .hoyiTypography(.caption)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    HoyiHairlineDivider()

                    // Recent associated shots (supports revert)
                    VStack(alignment: .leading, spacing: 8) {
                        Text(strings("beans_brew_loop_title"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        if relatedShots.isEmpty {
                            Text(strings("beans_recent_shots_empty"))
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                        } else {
                            ForEach(relatedShots.prefix(6), id: \.observation.id) { item in
                                relatedShotRow(item)
                            }
                        }
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
            }
        }
    }

    private func relatedShotRow(_ item: BrewJournalEntry) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(formattedTimestamp(item.observation.startedAtMs))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.ink)
                    if let doseMg = item.notes.doseMg {
                        Text("\(BeanQuantity.formatGrams(doseMg)) g")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.primary)
                            .monospacedDigit()
                    }
                    if let rating = item.notes.rating {
                        Text(String(repeating: "★", count: min(max(rating, 0), 5)))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.preheatAmber)
                    }
                }
                if !item.notes.taste.isEmpty {
                    Text(item.notes.taste)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if item.notes.doseMg != nil {
                Button {
                    pendingRevertShotId = item.observation.id
                } label: {
                    Text(strings.bi("退回豆子", "Revert"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
            }
        }
        .padding(10)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    // MARK: - Subviews & Formatting

    private func actionButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
    }

    private func phaseBadge(_ info: BeanPhaseInfo) -> some View {
        let (label, tint): (String, Color) = {
            switch info.phase {
            case .resting:
                let suffix = info.daysRemainingInPhase.map { " · D-\($0)" } ?? ""
                return (strings("bean_v3_phase_resting_short") + suffix, theme.preheatAmber)
            case .peak:
                let suffix = info.daysRemainingInPhase.map { " · \($0)d" } ?? ""
                return (strings("bean_v3_phase_peak_short") + suffix, theme.success)
            case .decline:
                let suffix = info.daysPastPeak.map { " · +\($0)d" } ?? ""
                return (strings("bean_v3_phase_decline_short") + suffix, theme.muted)
            case .frozen:
                return (strings("bean_v3_phase_frozen"), theme.water)
            case .chilled:
                return (strings("bean_v3_phase_chilled"), theme.water)
            case .transit:
                return (strings("bean_v3_status_transit"), theme.preheatAmber)
            case .done:
                return (strings("bean_v3_phase_done"), theme.muted)
            case .unknown:
                if let days = info.daysSinceRoast {
                    return (strings.bi("烘后 \(days) 天", "\(days)d"), theme.muted)
                }
                return (strings.bi("未知阶段", "Unknown"), theme.muted)
            }
        }()
        return badgePill(text: label, tint: tint)
    }

    private func badgePill(text: String, tint: Color) -> some View {
        Text(text)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.22 : 0.12)))
    }

    private func detailFacts(
        batch: BeanBatch,
        beanMeta: BeanMetadata,
        batchMeta: BatchMetadata,
        cost: BeanCostInfo?
    ) -> [(String, String)] {
        var rows: [(String, String)] = []
        if !beanMeta.roaster.isEmpty {
            rows.append((strings("bean_v3_roaster"), beanMeta.roaster))
        }
        let origin = [beanMeta.country, beanMeta.region, beanMeta.farm, beanMeta.altitude]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        if !origin.isEmpty {
            rows.append((strings("bean_v3_card_origin"), origin))
        }
        if !beanMeta.process.isEmpty {
            rows.append((strings("bean_v3_process"), beanMeta.process))
        }
        let roastParts = [beanMeta.roastLevel, beanMeta.agtron.map { "#\($0)" }]
            .compactMap { $0 }.filter { !$0.isEmpty }
        if !roastParts.isEmpty {
            rows.append((strings("bean_v3_roast_level"), roastParts.joined(separator: " · ")))
        }
        if let roastDay = BeanMetadataStore.effectiveRoastedOn(batch: batch, batchMeta: batchMeta) {
            rows.append((strings.bi("烘焙日期", "Roasted"), BeanCalendarDay.formatISO(epochDay: roastDay)))
        }
        if let openDay = BeanMetadataStore.effectiveOpenedOn(batch: batch, batchMeta: batchMeta) {
            rows.append((strings("beans_opened"), BeanCalendarDay.formatISO(epochDay: openDay)))
        }
        if let rest = beanMeta.restDays {
            rows.append((strings("bean_v3_rest_days"), "\(rest) d"))
        }
        if let peak = beanMeta.peakDays {
            rows.append((strings("bean_v3_peak_days"), "\(peak) d"))
        }
        if let cost {
            let symbol = currencySymbol(cost.currency)
            let perGram = String(format: "%@%.2f/g", symbol, cost.pricePerGramYuan)
            if let perCup = cost.costPerCupYuan {
                rows.append((strings("bean_v3_cost_per_cup"), String(format: "%@%.2f (%@)", symbol, perCup, perGram)))
            } else {
                rows.append((strings("bean_v3_price_per_gram"), perGram))
            }
        }
        if !beanMeta.lastGrind.isEmpty {
            rows.append((strings("bean_v3_last_grind"), beanMeta.lastGrind))
        }
        return rows
    }

    private func displayName(for batch: BeanBatch) -> String {
        let custom = store.beanMetadataSnapshot.beans[batch.bean.id]?.displayName ?? ""
        return custom.isEmpty ? batch.bean.name : custom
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

    private func formattedTimestamp(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: store.language.rawValue)
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1_000.0))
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
}

extension BatchBalance: @retroactive Identifiable {
    public var id: String { batch.id }
}
