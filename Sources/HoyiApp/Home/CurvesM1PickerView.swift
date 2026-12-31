import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Unified M2/M3 curve & sequence library:
/// - 100 factory curves, user custom curves (`draft-*`), 10 read-only preset sequences (`seq-preset-*`), and user sequences (`seq-*`)
/// - Proportional Master-Detail (`360pt` / `304pt` compact) on wide screens; list-first in-tab drill-in on narrow/portrait screens
/// - Scope/category filter pills + `RECENT` / `MOST_USED` sorting backed by `store.curveUsageStatsById`
/// - Persistent 6-second undo bar (`store.pendingDeletionBanner`) — never transient toast
/// - Quick-slot binding (`1...4` / `PresetSlots.userFacingSlots`)
struct CurvesM1PickerView: View {
    private enum LibraryScope: String, CaseIterable, Identifiable {
        case all
        case custom
        case sequences
        case factory

        var id: String { rawValue }
    }

    private enum SortOrder: String, CaseIterable, Identifiable {
        case defaultOrder
        case recent
        case mostUsed

        var id: String { rawValue }
    }

    private struct CustomEditorRequest: Identifiable {
        let id = UUID()
        let original: CustomCurveDocument?
        let prefill: CustomCurveDocument?
    }

    private struct SequenceEditorRequest: Identifiable {
        let id = UUID()
        let original: CurveSequenceDocument?
    }

    private struct ShareSheetRequest: Identifiable {
        let id = UUID()
        let item: CurveLibraryItem
    }

    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var searchQuery: String = ""
    @State private var selectedScope: LibraryScope = .all
    @State private var selectedCategory: String = "all"
    @State private var sortOrder: SortOrder = .defaultOrder
    @State private var inspectedItemId: String?
    @State private var showingNarrowDetail: Bool = false

    @State private var customEditorRequest: CustomEditorRequest?
    @State private var sequenceEditorRequest: SequenceEditorRequest?
    @State private var showImportSheet: Bool = false
    @State private var shareSheetRequest: ShareSheetRequest?
    @State private var pendingShareItem: CurveLibraryItem?
    @State private var pendingDeleteItem: CurveLibraryItem?

    @State private var filterHapticTrigger: Int = 0
    @State private var slotHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private let categories: [(id: String, key: String, zhCategory: String)] = [
        ("all", "curve_category_all", ""),
        ("dark", "curve_category_dark", "深烘"),
        ("medium", "curve_category_medium", "中烘"),
        ("light", "curve_category_light", "浅烘"),
        ("super", "curve_category_super", "超萃"),
    ]

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var allLibraryItems: [CurveLibraryItem] {
        if !store.allCurveLibraryItems.isEmpty {
            return store.allCurveLibraryItems
        }
        let factoryItems = (store.factoryCurveCatalog?.curves ?? []).map { curve in
            CurveLibraryItem(
                id: curve.id,
                name: curve.name,
                category: CurveLibrary.categoryName(for: curve.category),
                details: curve.tips,
                controlProfile: nil,
                factoryCurve: curve
            )
        }
        let customItems = store.customCurves.map { doc in
            CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: doc.category ?? "local-draft",
                details: "",
                controlProfile: nil,
                customDocument: doc
            )
        }
        let presetItems = store.presetSequences.map { seq in
            CurveLibraryItem(
                id: seq.id,
                name: seq.name,
                category: CurveSequenceStore.categoryKey,
                details: seq.brewNote ?? "",
                controlProfile: nil,
                sequenceDocument: seq
            )
        }
        let userSeqItems = store.userSequences.map { seq in
            CurveLibraryItem(
                id: seq.id,
                name: seq.name,
                category: CurveSequenceStore.categoryKey,
                details: seq.brewNote ?? "",
                controlProfile: nil,
                sequenceDocument: seq
            )
        }
        return factoryItems + customItems + presetItems + userSeqItems
    }

    private var filteredItems: [CurveLibraryItem] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let selectedCatZh = categories.first(where: { $0.id == selectedCategory })?.zhCategory ?? ""

        let matched = allLibraryItems.filter { item in
            switch selectedScope {
            case .all:
                break
            case .custom:
                guard item.customDocument != nil else { return false }
            case .sequences:
                guard item.sequenceDocument != nil else { return false }
            case .factory:
                guard item.factoryCurve != nil else { return false }
            }

            if selectedScope != .sequences && selectedCategory != "all" {
                if let factory = item.factoryCurve {
                    guard factory.category == selectedCategory else { return false }
                } else if let custom = item.customDocument {
                    guard custom.category == selectedCatZh else { return false }
                } else {
                    return false
                }
            }

            if trimmed.isEmpty { return true }
            if item.name.lowercased().contains(trimmed) || item.id.lowercased().contains(trimmed) {
                return true
            }
            if let tips = item.factoryCurve?.tips, tips.lowercased().contains(trimmed) {
                return true
            }
            if let note = item.sequenceDocument?.brewNote, note.lowercased().contains(trimmed) {
                return true
            }
            return false
        }

        switch sortOrder {
        case .defaultOrder:
            return matched
        case .recent:
            return matched.enumerated().sorted { lhs, rhs in
                let lt = store.curveUsageStatsById[lhs.element.id]?.lastUsedAtMs ?? -1
                let rt = store.curveUsageStatsById[rhs.element.id]?.lastUsedAtMs ?? -1
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }.map(\.element)
        case .mostUsed:
            return matched.enumerated().sorted { lhs, rhs in
                let lc = store.curveUsageStatsById[lhs.element.id]?.count ?? 0
                let rc = store.curveUsageStatsById[rhs.element.id]?.count ?? 0
                if lc != rc { return lc > rc }
                let lt = store.curveUsageStatsById[lhs.element.id]?.lastUsedAtMs ?? -1
                let rt = store.curveUsageStatsById[rhs.element.id]?.lastUsedAtMs ?? -1
                if lt != rt { return lt > rt }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    private var inspectedItem: CurveLibraryItem? {
        if let inspectedItemId, let found = allLibraryItems.first(where: { $0.id == inspectedItemId }) {
            return found
        }
        return store.activeCurveItem ?? filteredItems.first
    }

    var body: some View {
        VStack(spacing: 0) {
            if let banner = store.pendingDeletionBanner {
                undoDeletionBanner(banner)
                    .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                    .padding(.top, 10)
                    .hoyiReadableContentWidth(enabled: !decision.twoPaneAllowed)
            }

            if decision.twoPaneAllowed {
                let masterWidth: CGFloat = decision.compactHome
                    ? CGFloat(HoyiDesignMetrics.compactMasterPaneWidthPt)
                    : CGFloat(HoyiDesignMetrics.masterPaneWidthPt)
                HStack(alignment: .top, spacing: decision.compactHome ? 12 : 16) {
                    listPane
                        .hoyiTypeBoundary()
                        .frame(width: masterWidth)
                    detailPane
                        .hoyiTypeBoundary()
                        .frame(maxWidth: .infinity)
                }
                .padding(CGFloat(decision.compactHome ? 12 : HoyiDesignMetrics.cardPaddingPt))
            } else if showingNarrowDetail, inspectedItem != nil {
                // In-tab inline drill-in (never modal `.sheet`) so bottom navigation remains reachable.
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            showingNarrowDetail = false
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 14, weight: .medium))
                                Text(strings("curve_back"))
                                    .hoyiTypography(.action, weightOverride: 500)
                            }
                            .padding(.horizontal, 14)
                            .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiTinted(shape: .capsule))

                        detailPane.hoyiTypeBoundary()
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                    .hoyiReadableContentWidth(enabled: true)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear
                                .frame(height: 0)
                                .id("curves_list_top")
                            listPane
                                .hoyiTypeBoundary()
                                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                                .hoyiReadableContentWidth(enabled: true)
                        }
                    }
                    .onChange(of: selectedScope) { _, _ in
                        proxy.scrollTo("curves_list_top", anchor: .top)
                    }
                    .onChange(of: selectedCategory) { _, _ in
                        proxy.scrollTo("curves_list_top", anchor: .top)
                    }
                    .onChange(of: sortOrder) { _, _ in
                        proxy.scrollTo("curves_list_top", anchor: .top)
                    }
                    .onChange(of: searchQuery) { _, _ in
                        proxy.scrollTo("curves_list_top", anchor: .top)
                    }
                }
            }
        }
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.selection, trigger: filterHapticTrigger)
        .hoyiHaptic(.softImpact, trigger: slotHapticTrigger)
        .onAppear {
            if store.pendingIncomingCurveImport != nil {
                showImportSheet = true
            }
        }
        .onChange(of: store.pendingIncomingCurveImport) { _, next in
            if next != nil {
                showImportSheet = true
            }
        }
        .sheet(item: $customEditorRequest, onDismiss: {
            store.consumePendingCurveAiHandoffIfNeeded()
        }) { req in
            CustomCurveEditorView(
                store: store,
                original: req.original,
                prefill: req.prefill,
                onSaved: { saved in
                    inspectedItemId = saved.id
                },
                onDeleted: {
                    inspectedItemId = store.activeCurveId
                    showingNarrowDetail = false
                }
            )
        }
        .sheet(item: $sequenceEditorRequest, onDismiss: {
            if let pending = pendingShareItem {
                pendingShareItem = nil
                shareSheetRequest = ShareSheetRequest(item: pending)
            }
        }) { req in
            SequenceEditorSheetHost(
                store: store,
                original: req.original,
                onSaved: { saved in
                    inspectedItemId = saved.id
                },
                onDeleted: {
                    inspectedItemId = store.activeCurveId
                    showingNarrowDetail = false
                },
                onShare: { seq in
                    pendingShareItem = CurveLibraryItem(
                        id: seq.id,
                        name: seq.name,
                        category: CurveSequenceStore.categoryKey,
                        details: seq.brewNote ?? "",
                        controlProfile: nil,
                        sequenceDocument: seq
                    )
                    sequenceEditorRequest = nil
                }
            )
        }
        .sheet(isPresented: $showImportSheet) {
            CurveImportWorkbenchView(
                store: store,
                onSaved: { saved in
                    inspectedItemId = saved.id
                }
            )
        }
        .sheet(item: $shareSheetRequest) { req in
            CurveShareWorkbenchView(store: store, item: req.item)
        }
        .confirmationDialog(
            strings.bi("确认归档此条目？", "Archive this item?"),
            isPresented: Binding(
                get: { pendingDeleteItem != nil },
                set: { if !$0 { pendingDeleteItem = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let item = pendingDeleteItem {
                Button(strings.bi("删除（6秒内可撤销）", "Delete (6s Undo)"), role: .destructive) {
                    Task { await deleteItem(item) }
                }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {
                pendingDeleteItem = nil
            }
        }
    }

    // MARK: - Persistent 6s Undo Banner (Never Toast)

    private func undoDeletionBanner(_ banner: PendingCurveDeletionBanner) -> some View {
        let remainingSec = max(1, Int(ceil(Double(banner.remainingMs) / 1000.0)))
        return HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi("已归档「\(banner.name)」", "Archived \"\(banner.name)\""))
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(strings.bi("将在 \(remainingSec) 秒后确认移除", "Undo available for \(remainingSec)s"))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
            Spacer(minLength: 6)
            Button {
                slotHapticTrigger &+= 1
                Task { try? await store.undoPendingCurveDeletion() }
            } label: {
                Text(strings.bi("撤销", "Undo"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("curves_undo_delete_button")

            Button {
                store.dismissPendingDeletionBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.ink)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hoyiSurface(.semanticWarning)
    }

    // MARK: - List Pane

    private var listPane: some View {
        VStack(alignment: .leading, spacing: decision.compactHome ? 6 : 10) {
            if decision.navigation == .rail && !decision.compactHome {
                HStack(spacing: 8) {
                    Text(strings("ui_curves"))
                        .hoyiTypography(.title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(filteredItems.count)/\(allLibraryItems.count)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }

            // Creation & import toolbar (all 3 buttons remain directly reachable for fast access & UITests)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button {
                        customEditorRequest = CustomEditorRequest(original: nil, prefill: nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .bold))
                            Text(strings.bi("新建曲线", "New Curve"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .capsule))
                    .accessibilityIdentifier("curves_new_custom_button")

                    Button {
                        sequenceEditorRequest = SequenceEditorRequest(original: nil)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "list.bullet.rectangle.portrait")
                                .font(.system(size: 13, weight: .medium))
                            Text(strings.bi("新建序列", "New Sequence"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
                    .accessibilityIdentifier("curves_new_sequence_button")

                    Button {
                        showImportSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.system(size: 13, weight: .medium))
                            Text(strings.bi("导入", "Import"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
                    .accessibilityIdentifier("curves_import_button")

                    Button {
                        slotHapticTrigger &+= 1
                        store.openAiWorkbench()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 13, weight: .semibold))
                            Text(strings.bi("问 HOYI.AI", "Ask HOYI.AI"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
                    .accessibilityIdentifier("curves_open_ai_button")
                }
            }

            // Search input (preserved across font-size changes & Split View resizes)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(theme.muted)
                TextField(strings("curve_search_hint"), text: $searchQuery)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("curve_search_field")
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiChrome)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

            // Scope filter pills + sort selector
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryScope.allCases) { scope in
                        let selected = selectedScope == scope
                        Button {
                            selectedScope = scope
                            filterHapticTrigger &+= 1
                        } label: {
                            Text(scopeLabel(scope))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                .padding(.horizontal, 14)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    }

                    Menu {
                        ForEach(SortOrder.allCases) { order in
                            Button {
                                sortOrder = order
                                filterHapticTrigger &+= 1
                            } label: {
                                if sortOrder == order {
                                    Label(sortLabel(order), systemImage: "checkmark")
                                } else {
                                    Text(sortLabel(order))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 12, weight: .medium))
                            Text(sortLabel(sortOrder))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        }
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                        .background(Capsule(style: .continuous).fill(theme.selected))
                    }
                    .accessibilityIdentifier("curves_sort_menu")
                }
            }

            // Category filter pills (applicable to factory/all curves; omitted on sequences & compact custom scope)
            if selectedScope != .sequences && !(decision.compactHome && selectedScope == .custom) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(categories, id: \.id) { category in
                            let selected = selectedCategory == category.id
                            Button {
                                selectedCategory = category.id
                                filterHapticTrigger &+= 1
                            } label: {
                                Text(strings(category.key))
                                    .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(selected ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        }
                    }
                }
            }

            if decision.twoPaneAllowed {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear
                                .frame(height: 0)
                                .id("curves_list_top")
                            curveListRows
                        }
                    }
                    .id("\(selectedScope.rawValue)|\(selectedCategory)|\(sortOrder.rawValue)|\(listThemeIdentity)")
                    .onChange(of: searchQuery) { _, _ in
                        proxy.scrollTo("curves_list_top", anchor: .top)
                    }
                }
            } else {
                curveListRows
            }
        }
    }

    private var listThemeIdentity: String {
        "\(theme.isDark)|\(theme.isStudio)|\(theme.appearance.palette.rawValue)|\(store.language.rawValue)|\(store.fontSize.rawValue)"
    }

    private var curveListRows: some View {
        LazyVStack(spacing: 8) {
            if filteredItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 24, weight: .regular))
                        .foregroundStyle(theme.muted)
                    Text(strings.bi("没有匹配的曲线或序列", "No matching curves or sequences"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
            }

            ForEach(filteredItems, id: \.id) { item in
                let isActive = store.activeCurveId == item.id
                let isInspected = decision.twoPaneAllowed && inspectedItem?.id == item.id
                let assignedSlots = Array(PresetSlots.userFacingSlots).filter { store.quickSlotCurveIds[$0] == item.id }
                let usageCount = store.curveUsageStatsById[item.id]?.count ?? 0

                Button {
                    inspectedItemId = item.id
                    if !decision.twoPaneAllowed {
                        showingNarrowDetail = true
                    }
                } label: {
                    HStack(spacing: 12) {
                        itemMiniPreview(item)
                            .frame(width: 64, height: 38)
                            .padding(4)
                            .hoyiSurface(.innerCell, cornerRadius: 8, photoWallpaper: isPhotoWallpaper)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.name)
                                    .hoyiTypography(.action, weightOverride: isActive ? 700 : 500)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                if isActive {
                                    badgePill(strings.bi("当前", "Active"), fill: theme.primary, text: theme.onPrimary)
                                } else if item.customDocument != nil {
                                    badgePill(strings.bi("自建", "Custom"), fill: theme.selected, text: theme.ink)
                                } else if let seq = item.sequenceDocument {
                                    badgePill(seq.isPreset ? strings.bi("预设", "Preset") : strings.bi("序列", "Seq"), fill: theme.selected, text: theme.ink)
                                }
                            }
                            Text(rowSummary(for: item, usageCount: usageCount))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if !assignedSlots.isEmpty {
                            Text(assignedSlots.map { "S\($0)" }.joined(separator: " "))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule(style: .continuous).fill(theme.selected))
                        }

                        if !decision.twoPaneAllowed {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.muted)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .hoyiSurface(isInspected ? .selectedCard : .card, photoWallpaper: isPhotoWallpaper)
                }
                .buttonStyle(.hoyiRow(cornerRadius: theme.cardRadius))
                .accessibilityIdentifier("curve_row_\(item.id)")
            }
        }
        .id("curves_rows|\(listThemeIdentity)")
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let item = inspectedItem {
            if decision.twoPaneAllowed {
                ScrollView {
                    detailCardContent(for: item)
                }
            } else {
                detailCardContent(for: item)
            }
        }
    }

    private func detailCardContent(for item: CurveLibraryItem) -> some View {
        let isActive = store.activeCurveId == item.id
        let stats = store.curveUsageStatsById[item.id]

        return VStack(alignment: .leading, spacing: 16) {
            if let factory = item.factoryCurve {
                factoryDetailSection(factory, item: item, isActive: isActive, stats: stats).hoyiTypeBoundary()
            } else if let custom = item.customDocument {
                customDetailSection(custom, item: item, isActive: isActive, stats: stats).hoyiTypeBoundary()
            } else if let sequence = item.sequenceDocument {
                sequenceDetailSection(sequence, item: item, isActive: isActive, stats: stats).hoyiTypeBoundary()
            }

            HoyiHairlineDivider()

            // Primary Select Active Curve / Sequence CTA (single primary CTA in detail pane)
            Button {
                slotHapticTrigger &+= 1
                Task { await store.selectCurve(id: item.id) }
            } label: {
                Text(isActive ? strings.bi("已设为当前冲煮方案", "Selected as Active") : strings("home_curve_select"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(isActive
                ? .hoyiTinted(shape: .rounded(theme.primaryActionRadius))
                : .hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .accessibilityIdentifier("curve_select_active_button")

            // Quick Slots 1–4 binding (`PresetSlots.userFacingSlots`)
            VStack(alignment: .leading, spacing: 8) {
                Text(strings("curve_assign_slot"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    ForEach(Array(PresetSlots.userFacingSlots), id: \.self) { slot in
                        let assignedHere = store.quickSlotCurveIds[slot] == item.id
                        Button {
                            slotHapticTrigger &+= 1
                            Task {
                                await store.bindQuickSlot(slot, toCurveId: assignedHere ? nil : item.id)
                            }
                        } label: {
                            Text("S\(slot)")
                                .hoyiTypography(.action, weightOverride: assignedHere ? 700 : 500)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(assignedHere
                            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                        .accessibilityLabel("\(strings("curve_choose_slot")) \(slot)")
                    }
                }
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
        .hoyiTypeBoundary()
    }

    private func factoryDetailSection(
        _ curve: FactoryCurve,
        item: CurveLibraryItem,
        isActive: Bool,
        stats: CurveUsageStats?
    ) -> some View {
        let proofPassed = store.isWireProofValid(for: curve, scaleConnected: false, slot: 7)
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(curve.name)
                    .hoyiTypography(.title, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    badgePill(localizedFactoryCategory(curve.category), fill: theme.innerCellFill, text: theme.muted)
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.innerCellFill, text: theme.muted)
                    }
                }
            }

            FactoryCurveSparklineView(curve: curve, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .padding(12)
                .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                paramTile(label: strings("task_chart_temperature"), value: "\(curve.temperatureC) °C", color: theme.temperature)
                paramTile(label: strings.bi("总水量", "Water"), value: "\(curve.flowMl) ml", color: theme.water)
                paramTile(label: strings.bi("预浸泡", "Preinfusion"), value: "\(curve.preinfusionSeconds) s", color: theme.flow)
                paramTile(label: strings.bi("目标重量", "Target Wt"), value: curve.weightTenthsGram > 0 ? String(format: "%.1f g", Double(curve.weightTenthsGram) / 10.0) : "—", color: theme.weight)
            }

            if !curve.tips.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(curve.tips)
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Stage breakdown with locked 4-stage semantic color anchors
            VStack(alignment: .leading, spacing: 8) {
                ForEach(0..<min(max(curve.segmentCount, 1), 4), id: \.self) { index in
                    let stageColor = theme.stageColors[index % theme.stageColors.count]
                    let isFlow = curve.variableFlowLogic && index > 0
                    let unit = isFlow ? "ml/s" : "bar"
                    let targetValue = String(format: "%.1f %@", Double(curve.targets[index]) / 10.0, unit)
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(stageColor)
                            .frame(width: 4, height: 16)
                        Text(strings.bi("阶段 \(index + 1)", "Stage \(index + 1)"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Text("\(targetValue) · \(curve.segmentFlowMl[index]) ml")
                            .hoyiNumericReadout(.auxiliary, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.muted)
                    }
                }
            }
            .padding(12)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

            Button {
                customEditorRequest = CustomEditorRequest(original: nil, prefill: convertFactoryToCustomDraft(curve))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 14, weight: .medium))
                    Text(strings.bi("复制为自定义曲线", "Duplicate as Custom"))
                        .hoyiTypography(.action, weightOverride: 500)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

            HoyiInlineFooterNote(
                text: proofPassed
                    ? strings("curve_details_proof_available")
                    : strings.bi("暂不支持直接启动", "Unavailable to start"),
                warning: !proofPassed
            )
        }
    }

    private func customDetailSection(
        _ doc: CustomCurveDocument,
        item: CurveLibraryItem,
        isActive: Bool,
        stats: CurveUsageStats?
    ) -> some View {
        let executable = CustomCurveAdapter.profile(doc, scaleConnected: false, slot: 7) != nil
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(doc.name)
                    .hoyiTypography(.title, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    badgePill(
                        doc.controlMode == .flow ? strings.bi("流控", "Flow") : strings.bi("压控", "Pressure"),
                        fill: theme.selected,
                        text: theme.ink
                    )
                    if let cat = doc.category {
                        badgePill(cat, fill: theme.innerCellFill, text: theme.muted)
                    }
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.innerCellFill, text: theme.muted)
                    }
                }
            }

            CustomCurveSparklineView(document: doc, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 160)
                .padding(12)
                .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                paramTile(label: strings("task_chart_temperature"), value: "\(doc.temperatureC) °C", color: theme.temperature)
                paramTile(label: strings.bi("总水量", "Water"), value: "\(doc.assignedWaterTenthsMl / 10) ml", color: theme.water)
                paramTile(label: strings.bi("预浸泡", "Preinfusion"), value: "\(doc.configuration?.preinfusionSeconds ?? 0) s", color: theme.flow)
                paramTile(label: strings.bi("目标重量", "Target Wt"), value: doc.targetHundredthsGram > 0 ? String(format: "%.1f g", Double(doc.targetHundredthsGram) / 10.0) : "—", color: theme.weight)
            }

            HStack(spacing: 8) {
                if doc.isEditable {
                    Button {
                        customEditorRequest = CustomEditorRequest(original: doc, prefill: nil)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "pencil")
                                .font(.system(size: 14, weight: .medium))
                            Text(strings.bi("编辑", "Edit"))
                                .hoyiTypography(.action, weightOverride: 500)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                }

                Button {
                    shareSheetRequest = ShareSheetRequest(item: item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("分享", "Share"))
                            .hoyiTypography(.action, weightOverride: 500)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("curves_share_button")

                Button {
                    pendingDeleteItem = item
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 15, weight: .medium))
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .accessibilityLabel(strings.bi("删除自定义曲线", "Delete Custom Curve"))
            }

            HoyiInlineFooterNote(
                text: executable
                    ? strings.bi("支持直接启动", "Ready to brew")
                    : strings.bi("仅可预览，参数暂不符合启动范围", "Preview only; parameters outside start limits"),
                warning: !executable
            )
        }
    }

    private func sequenceDetailSection(
        _ seq: CurveSequenceDocument,
        item: CurveLibraryItem,
        isActive: Bool,
        stats: CurveUsageStats?
    ) -> some View {
        let runs = seq.buildRuns()
        let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
        let totalSec = runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }
        let highPressure = SequenceSafetyInspector.hasHighPressureChannelingRisk(seq)

        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(seq.name)
                    .hoyiTypography(.title, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    badgePill(seq.isPreset ? strings.bi("只读预设", "Read-Only Preset") : strings.bi("自定义序列", "User Sequence"), fill: theme.selected, text: theme.ink)
                    badgePill(
                        seq.mode == .autoPour ? strings.bi("定时分段", "Auto Pour") : strings.bi("自由组合", "Custom Group"),
                        fill: theme.innerCellFill,
                        text: theme.muted
                    )
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.innerCellFill, text: theme.muted)
                    }
                }
            }

            if highPressure {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.alarm)
                    Text(strings.bi(
                        "含较高压力段（> 2.0 bar），手冲时请注意通道风险。",
                        "Includes a pressure stage above 2.0 bar; watch for channeling."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
            }

            SequenceTimelinePreviewView(document: seq, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 140)
                .padding(12)
                .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                paramTile(label: strings.bi("轮数", "Runs"), value: "\(runs.count)", color: theme.primary)
                paramTile(label: strings.bi("总水量", "Water"), value: "\(totalMl) ml", color: theme.water)
                paramTile(label: strings("task_chart_temperature"), value: "\(runs.first?.desiredTemperatureC ?? 93) °C", color: theme.temperature)
                paramTile(label: strings.bi("总时长", "Time"), value: "~\(totalSec) s", color: theme.flow)
            }

            if let note = CurveSequenceCatalog.preparationNote(for: seq) ?? seq.brewNote {
                Text(note)
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    sequenceEditorRequest = SequenceEditorRequest(original: seq)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: seq.isPreset ? "doc.on.doc" : "pencil")
                            .font(.system(size: 14, weight: .medium))
                        Text(seq.isPreset ? strings.bi("查看 / 复制", "Inspect / Duplicate") : strings.bi("编辑", "Edit"))
                            .hoyiTypography(.action, weightOverride: 500)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

                Button {
                    shareSheetRequest = ShareSheetRequest(item: item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("分享", "Share"))
                            .hoyiTypography(.action, weightOverride: 500)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("curves_share_button")

                if seq.isUserEditable {
                    Button {
                        pendingDeleteItem = item
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 15, weight: .medium))
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                    .accessibilityLabel(strings.bi("删除序列", "Delete Sequence"))
                }
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func itemMiniPreview(_ item: CurveLibraryItem) -> some View {
        if let factory = item.factoryCurve {
            FactoryCurveSparklineView(curve: factory)
        } else if let custom = item.customDocument {
            CustomCurveSparklineView(document: custom)
        } else if let seq = item.sequenceDocument {
            SequenceTimelinePreviewView(document: seq)
        } else {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(theme.innerCellFill)
        }
    }

    private func rowSummary(for item: CurveLibraryItem, usageCount: Int64) -> String {
        let usageSuffix = usageCount > 0 ? " · ×\(usageCount)" : ""
        if let c = item.factoryCurve {
            return "\(c.temperatureC)°C · \(c.flowMl) ml · \(c.segmentCount)\(strings.bi("段", " stg"))\(usageSuffix)"
        }
        if let doc = item.customDocument {
            return "\(doc.temperatureC)°C · \(doc.assignedWaterTenthsMl / 10) ml · \(doc.stages.count)\(strings.bi("段", " stg"))\(usageSuffix)"
        }
        if let seq = item.sequenceDocument {
            let runs = seq.buildRuns()
            let totalMl = runs.reduce(0) { $0 + $1.plannedWaterMl }
            return "\(runs.count)\(strings.bi("轮", " runs")) · \(totalMl) ml\(usageSuffix)"
        }
        return item.id
    }

    private func scopeLabel(_ scope: LibraryScope) -> String {
        switch scope {
        case .all: return strings.bi("全部", "All")
        case .custom: return strings.bi("自建", "Custom")
        case .sequences: return strings.bi("序列", "Sequences")
        case .factory: return strings.bi("工厂", "Factory")
        }
    }

    private func sortLabel(_ order: SortOrder) -> String {
        switch order {
        case .defaultOrder: return strings.bi("默认", "Default")
        case .recent: return strings.bi("最近", "Recent")
        case .mostUsed: return strings.bi("最常", "Most Used")
        }
    }

    private func localizedFactoryCategory(_ raw: String) -> String {
        switch raw.lowercased() {
        case "light": return strings("curve_category_light")
        case "medium": return strings("curve_category_medium")
        case "dark": return strings("curve_category_dark")
        case "super": return strings("curve_category_super")
        default: return raw
        }
    }

    private func badgePill(_ text: String, fill: Color, text textColor: Color) -> some View {
        Text(text)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(textColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(fill))
    }

    private func paramTile(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(color)
            Text(value)
                .hoyiNumericReadout(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func convertFactoryToCustomDraft(_ curve: FactoryCurve) -> CustomCurveDocument {
        let count = min(max(curve.segmentCount, 1), 4)
        let activeStages = (0..<count).map { idx in
            CustomCurveDocument.Stage(target: curve.targets[idx], waterTenthsMl: curve.segmentFlowMl[idx] * 10)
        }
        let inactive = (count..<4).map { idx in
            CustomCurveDocument.Stage(target: curve.targets[idx], waterTenthsMl: curve.segmentFlowMl[idx] * 10)
        }
        let mode: CustomCurveDocument.ControlMode = curve.variableFlowLogic ? .flow : .pressure
        let catZh = CurveLibrary.categoryName(for: curve.category)
        let validCat = CustomCurveDocument.allowedCategories.contains(catZh) ? catZh : nil
        return CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: "\(curve.name) Copy",
            temperatureC: min(max(curve.temperatureC, 75), 105),
            targetHundredthsGram: min(max(curve.weightTenthsGram * 10, 0), 20000),
            controlMode: mode,
            stages: activeStages,
            totalWaterLimitMl: curve.flowMl,
            configuration: (mode == .flow || curve.preinfusionSeconds > 0 || curve.firstDurationSeconds > 0 || curve.pressureLogic)
                ? .init(
                    pressureLogic: curve.pressureLogic,
                    variableFlowLogic: curve.variableFlowLogic,
                    firstSegmentFlowMode: false,
                    preinfusionSeconds: min(max(curve.preinfusionSeconds, 0), 127),
                    firstDurationSeconds: min(max(curve.firstDurationSeconds, 0), 254),
                    compensationHundredthsGram: curve.weightCompensationTenthsGram * 10,
                    inactiveStages: inactive
                )
                : nil,
            category: validCat
        )
    }

    private func deleteItem(_ item: CurveLibraryItem) async {
        pendingDeleteItem = nil
        do {
            if let doc = item.customDocument {
                _ = try await store.deleteCustomCurve(id: doc.id, expected: doc)
            } else if let seq = item.sequenceDocument, seq.isUserEditable {
                _ = try await store.deleteUserSequence(id: seq.id, expected: seq)
            }
            if inspectedItemId == item.id {
                inspectedItemId = store.activeCurveId
                showingNarrowDetail = false
            }
        } catch {
            store.statusBannerMessage = error.localizedDescription
        }
    }
}

private struct SequenceEditorSheetHost: View {
    @Bindable var store: AppShellStore
    let original: CurveSequenceDocument?
    let onSaved: (CurveSequenceDocument) -> Void
    let onDeleted: () -> Void
    let onShare: (CurveSequenceDocument) -> Void

    var body: some View {
        CurveSequenceEditorView(
            store: store,
            original: original,
            onSaved: onSaved,
            onDeleted: onDeleted,
            onShare: onShare
        )
    }
}

/// Pure SwiftUI `Canvas` sparkline rendering factory curve stages via shared `CurveStageSparklineView`
/// with locked semantic colors, Fritsch–Carlson monotone cubic transitions, C¹ pressure↔flow gradient
/// bridges, optional area fills, dashed gridlines, and clear Y/X axis labels when `showAxes` is enabled.
struct FactoryCurveSparklineView: View {
    let curve: FactoryCurve
    var showAxes: Bool = false
    var showAreaFill: Bool = false

    var body: some View {
        let stages = CurveStageSplinePlanner.stages(
            from: FactoryCurveSparklinePlanner.points(for: curve)
        )
        CurveStageSparklineView(
            stages: stages,
            totalWaterMl: curve.flowMl,
            showAxes: showAxes,
            showAreaFill: showAreaFill,
            hasFlowFallback: curve.variableFlowLogic
        )
    }
}
