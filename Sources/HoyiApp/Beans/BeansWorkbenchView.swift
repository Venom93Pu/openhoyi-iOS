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

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isPhotoWallpaper: Bool {
        if case .photo = store.pageBackgroundConfig.choice {
            return true
        }
        return false
    }

    private var cardBackground: Color {
        isPhotoWallpaper ? theme.surface.opacity(0.95) : theme.surface
    }

    private var elevatedBackground: Color {
        isPhotoWallpaper ? theme.page.opacity(0.94) : theme.page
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
            headerBar

            if layout.compactHome {
                compactStripBar
            } else {
                feedbackBanners
                preparedDoseBanner
                if todayMenuMode {
                    todayMenuCurationBar
                }
            }

            contentArea
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .task(id: selectedBalance?.batch.id) {
            syncDoseDraftIfNeeded()
        }
        .sheet(isPresented: $showingCurationSheet) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        feedbackBanners
                        preparedDoseBanner
                        todayMenuCurationBar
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

    private var headerStripBackground: Color {
        if isPhotoWallpaper {
            return theme.surface.opacity(0.76)
        }
        return store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.surface
    }

    private var headerBar: some View {
        let showHeading = layout.navigation == .rail || todayMenuMode
        return HStack(spacing: 10) {
            if showHeading {
                VStack(alignment: .leading, spacing: 2) {
                    Text(todayMenuMode ? strings("today_menu_title") : strings("ui_beans"))
                        .hoyiTypography(layout.compactHome ? .section : .title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    if todayMenuMode {
                        Text(store.todayMenuSnapshot.barSignature)
                            .hoyiTypography(.navBottomLabel, weightOverride: 500)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            Button {
                todayMenuMode.toggle()
                if todayMenuMode {
                    signatureDraft = store.todayMenuSnapshot.customBarSignature ?? store.todayMenuSnapshot.barSignature
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: todayMenuMode ? "menucard.fill" : "menucard")
                        .font(.system(size: 14, weight: .medium))
                    Text(strings("today_menu_title"))
                        .hoyiTypography(.navBottomLabel, weightOverride: todayMenuMode ? 700 : 500)
                        .lineLimit(1)
                }
                .foregroundStyle(todayMenuMode ? theme.onPrimary : theme.ink)
                .padding(.horizontal, 12)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(Capsule().fill(todayMenuMode ? theme.primary : cardBackground))
                .overlay(Capsule().stroke(todayMenuMode ? theme.primary : theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("beans_today_menu_toggle")

            Button {
                showingAddSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .bold))
                    if layout.twoPaneAllowed || !layout.compactHome {
                        Text(strings.bi("入库", "Add"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(theme.onPrimary)
                .padding(.horizontal, 14)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(Capsule().fill(theme.primary))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings("beans_add"))
            .accessibilityIdentifier("beans_add_batch_button")
        }
        .padding(.horizontal, CGFloat(layout.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 8)
        .background(headerStripBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }

    // MARK: - Inline Feedback & Prepared Dose Banners

    @ViewBuilder
    private var feedbackBanners: some View {
        if let actionError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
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
                        .foregroundStyle(theme.ink)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .background(theme.warningSurface)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.warningBorder).frame(height: 1)
            }
        } else if let statusNotice {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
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
                        .foregroundStyle(theme.muted)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, 16)
            .padding(.trailing, 4)
            .background(cardBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.border).frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var preparedDoseBanner: some View {
        if let dose = store.beanPreparationState {
            HStack(spacing: 10) {
                Image(systemName: "cup.and.saucer.fill")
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
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                    } else {
                        Text(strings.bi(
                            "未扣减库存 · 完成有效萃取后自动扣减",
                            "Deferred deduction · deducted after a real extraction"
                        ))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                    }
                }
                Spacer(minLength: 8)
                Button {
                    Task { await clearPreparedDose() }
                } label: {
                    Text(strings.bi("清除", "Clear"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.alarm)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule().fill(elevatedBackground))
                        .overlay(Capsule().stroke(theme.alarm.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isBusy)
                .accessibilityIdentifier("beans_clear_prepared_button")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(theme.selected.opacity(isPhotoWallpaper ? 0.96 : 1.0))
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.primary.opacity(0.35)).frame(height: 1)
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
                                    .foregroundStyle(theme.alarm)
                                Text(actionError)
                                    .lineLimit(1)
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .hoyiTypography(.navBottomLabel, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(theme.warningSurface))
                            .overlay(Capsule().stroke(theme.warningBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    } else if let statusNotice {
                        Button {
                            self.statusNotice = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(theme.success)
                                Text(statusNotice)
                                    .lineLimit(1)
                            }
                            .hoyiTypography(.navBottomLabel, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(cardBackground))
                            .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    if let dose = store.beanPreparationState {
                        Button {
                            Task { await clearPreparedDose() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "cup.and.saucer.fill")
                                    .foregroundStyle(theme.primary)
                                Text("\(dose.beanName) · \(BeanQuantity.formatGrams(dose.amountMg))g")
                                    .lineLimit(1)
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(theme.alarm)
                            }
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(theme.selected))
                            .overlay(Capsule().stroke(theme.primary.opacity(0.4), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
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
                                Text(strings.bi(
                                    "在架 \(visibleBalances.count) · 管理",
                                    "On Menu \(visibleBalances.count) · Manage"
                                ))
                                .lineLimit(1)
                            }
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.primary)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(elevatedBackground))
                            .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
            }
            .background(headerStripBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(theme.border).frame(height: 1)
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
                    HStack(spacing: 4) {
                        Image(systemName: "pencil")
                        Text(strings.bi("吧台署名", "Bar Sign"))
                    }
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(theme.primary)
                    .padding(.horizontal, 10)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(Capsule().fill(elevatedBackground))
                    .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            if showingSignatureEditor {
                HStack(spacing: 8) {
                    TextField(strings("today_menu_manage_signature_label"), text: $signatureDraft)
                        .textFieldStyle(.plain)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                        .onChange(of: signatureDraft) { _, newValue in
                            let capped = capUTF16(newValue, maxUnits: TodayBeanMenuStore.maxSignatureChars)
                            if capped != newValue {
                                signatureDraft = capped
                            }
                        }

                    Text("\(signatureDraft.utf16.count)/\(TodayBeanMenuStore.maxSignatureChars)")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()

                    Button {
                        Task { await saveBarSignature() }
                    } label: {
                        Text(strings("today_menu_manage_done"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.onPrimary)
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(theme.primary))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
            }

            if !store.todayMenuSnapshot.hiddenBatchIds.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text(strings.bi("已隐藏：", "Hidden:"))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                        ForEach(store.beanBalances.filter { store.todayMenuSnapshot.hiddenBatchIds.contains($0.batch.id) }, id: \.batch.id) { hidden in
                            Button {
                                Task { await toggleHidden(batchId: hidden.batch.id) }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(displayName(for: hidden.batch))
                                        .lineLimit(1)
                                    Image(systemName: "eye")
                                }
                                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(elevatedBackground))
                                .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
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
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                        ForEach(holdBalancesInMenu, id: \.batch.id) { hold in
                            let shown = store.todayMenuSnapshot.shownHoldBatchIds.contains(hold.batch.id)
                            Button {
                                Task { await toggleHold(batchId: hold.batch.id) }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: shown ? "checkmark.circle.fill" : "circle")
                                    Text(displayName(for: hold.batch))
                                        .lineLimit(1)
                                }
                                .hoyiTypography(.navBottomLabel, weightOverride: shown ? 700 : 500)
                                .foregroundStyle(shown ? theme.onPrimary : theme.ink)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(shown ? theme.primary : elevatedBackground))
                                .overlay(Capsule().stroke(shown ? theme.primary : theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, CGFloat(layout.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 8)
        .background(headerStripBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
        }
    }

    // MARK: - Responsive Two-Pane / Single-Pane Content

    @ViewBuilder
    private var contentArea: some View {
        if store.beanBalances.isEmpty {
            emptyState
        } else if layout.twoPaneAllowed {
            HStack(alignment: .top, spacing: layout.compactHome ? 12 : 16) {
                listPane
                    .frame(maxWidth: layout.compactHome ? 270 : 380)
                detailPane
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
                            Text(strings("beans_back_to_list"))
                        }
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule().fill(cardBackground))
                        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    detailPane
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
        } else {
            ScrollView {
                listPane
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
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
                    .foregroundStyle(theme.onPrimary)
                    .padding(.horizontal, 24)
                    .hoyiPrimaryTouchTarget()
                    .background(Capsule().fill(theme.primary))
            }
            .buttonStyle(.plain)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List Pane

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            if layout.twoPaneAllowed {
                ScrollView {
                    listRows
                }
            } else {
                listRows
            }
        }
    }

    private var listRows: some View {
        LazyVStack(spacing: 8) {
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
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }

            ForEach(visibleBalances, id: \.batch.id) { balance in
                batchRowCard(balance)
            }

            if hiddenCount > 0 {
                Button {
                    showArchived.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showArchived ? "chevron.up" : "archivebox")
                        Text(showArchived
                            ? strings("beans_archived_toggle_hide")
                            : strings.format("beans_archived_toggle_show", hiddenCount))
                    }
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func batchRowCard(_ balance: BatchBalance) -> some View {
        let isSelected = selectedBalance?.batch.id == balance.batch.id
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
                            .font(.system(size: 11))
                            .foregroundStyle(theme.primary)
                    }
                    Text(displayName(for: balance.batch))
                        .hoyiTypography(.action, weightOverride: isSelected ? 700 : 500)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(BeanQuantity.formatGrams(balance.balanceMg)) g")
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(balance.balanceMg > 0 ? theme.ink : theme.muted)
                        .monospacedDigit()
                }

                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .hoyiTypography(.navBottomLabel)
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
            .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(isSelected ? theme.selected : cardBackground))
            .overlay(
                RoundedRectangle(cornerRadius: theme.cardRadius)
                    .stroke(isSelected ? theme.primary : theme.border, lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("beans_row_\(balance.batch.id)")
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
                VStack(alignment: .leading, spacing: 14) {
                    // Header
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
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
                            .hoyiTypography(.compactMetric, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .monospacedDigit()
                    }

                    // Key facts grid
                    let infoItems = detailFacts(batch: balance.batch, beanMeta: beanMeta, batchMeta: batchMeta, cost: cost)
                    if !infoItems.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                            ForEach(infoItems, id: \.0) { label, value in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(label)
                                        .hoyiTypography(.navBottomLabel)
                                        .foregroundStyle(theme.muted)
                                    Text(value)
                                        .hoyiTypography(.auxiliary, weightOverride: 500)
                                        .foregroundStyle(theme.ink)
                                        .lineLimit(2)
                                }
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                            }
                        }
                    }

                    if !beanMeta.flavorNotes.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(strings("beans_flavor"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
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
                        Text(strings("dose_subtitle"))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 10) {
                            HStack(spacing: 6) {
                                TextField("18", text: $doseDraftGrams)
                                    .keyboardType(.decimalPad)
                                    .textFieldStyle(.plain)
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 72)
                                    .frame(minHeight: 48)
                                Text("g")
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(theme.muted)
                            }
                            .padding(.horizontal, 12)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                            Button {
                                Task { await prepareDose(for: balance) }
                            } label: {
                                Text(strings.bi("备豆（不提前扣库）", "Prepare Dose"))
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .foregroundStyle(canPrepareDose(balance) ? theme.onPrimary : theme.onDisabled)
                                    .frame(maxWidth: .infinity)
                                    .hoyiPrimaryTouchTarget()
                                    .background(
                                        RoundedRectangle(cornerRadius: theme.controlRadius)
                                            .fill(canPrepareDose(balance) ? theme.primary : theme.disabled)
                                    )
                            }
                            .buttonStyle(.plain)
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
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(projected >= 0 ? theme.muted : theme.alarm)
                            .monospacedDigit()
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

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

                    if !beanMeta.brewNotes.isEmpty || !batchMeta.remark.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(strings("bean_v3_brew_notes"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.muted)
                            if !beanMeta.brewNotes.isEmpty {
                                Text(beanMeta.brewNotes)
                                    .hoyiTypography(.auxiliary)
                                    .foregroundStyle(theme.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if !batchMeta.remark.isEmpty {
                                Text(batchMeta.remark)
                                    .hoyiTypography(.navBottomLabel)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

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
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }
        }
    }

    private func relatedShotRow(_ item: BrewJournalEntry) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(formattedTimestamp(item.observation.startedAtMs))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                    if let doseMg = item.notes.doseMg {
                        Text("\(BeanQuantity.formatGrams(doseMg)) g")
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.primary)
                            .monospacedDigit()
                    }
                    if let rating = item.notes.rating {
                        Text(String(repeating: "★", count: min(max(rating, 0), 5)))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.preheatAmber)
                    }
                }
                if !item.notes.taste.isEmpty {
                    Text(item.notes.taste)
                        .hoyiTypography(.navBottomLabel)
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
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
                        .foregroundStyle(theme.alarm)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule().fill(elevatedBackground))
                        .overlay(Capsule().stroke(theme.alarm.opacity(0.4), lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    // MARK: - Subviews & Formatting

    private func actionButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                Text(title)
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(theme.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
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
            .hoyiTypography(.navBottomLabel, weightOverride: 700)
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(tint.opacity(theme.isDark ? 0.22 : 0.12)))
            .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 1))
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
