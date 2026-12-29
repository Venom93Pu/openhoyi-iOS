import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Unified M2 curve & sequence library:
/// - 100 factory curves, user custom curves (`draft-*`), 10 read-only preset sequences (`seq-preset-*`), and user sequences (`seq-*`)
/// - Scope/category filter pills + `RECENT` / `MOST_USED` sorting backed by `store.curveUsageStatsById`
/// - Persistent 6-second undo bar (`store.pendingDeletionBanner`) — never transient toast
/// - Quick-slot binding (`1...4` / `PresetSlots.userFacingSlots`)
/// - Toolbar actions for New Custom Curve, New Sequence, Import (auto-opens on `pendingIncomingCurveImport`), and Share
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

    @State private var customEditorRequest: CustomEditorRequest?
    @State private var sequenceEditorRequest: SequenceEditorRequest?
    @State private var showImportSheet: Bool = false
    @State private var shareSheetRequest: ShareSheetRequest?
    @State private var pendingShareItem: CurveLibraryItem?
    @State private var pendingDeleteItem: CurveLibraryItem?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private let categories: [(id: String, key: String, zhCategory: String)] = [
        ("all", "curve_category_all", ""),
        ("dark", "curve_category_dark", "深烘"),
        ("medium", "curve_category_medium", "中烘"),
        ("light", "curve_category_light", "浅烘"),
        ("super", "curve_category_super", "超萃"),
    ]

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
            }

            if decision.twoPaneAllowed {
                HStack(alignment: .top, spacing: 16) {
                    listPane
                        .frame(maxWidth: .infinity)
                    detailPane
                        .frame(maxWidth: .infinity)
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if inspectedItem != nil {
                            detailPane
                        }
                        listPane
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            }
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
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
        .sheet(item: $customEditorRequest) { req in
            CustomCurveEditorView(
                store: store,
                original: req.original,
                prefill: req.prefill,
                onSaved: { saved in
                    inspectedItemId = saved.id
                },
                onDeleted: {
                    inspectedItemId = store.activeCurveId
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
                .foregroundStyle(theme.preheatAmber)
            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi("已归档「\(banner.name)」", "Archived \"\(banner.name)\""))
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                Text(strings.bi("将在 \(remainingSec) 秒后确认移除", "Undo available for \(remainingSec)s"))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
            Spacer(minLength: 6)
            Button {
                Task { try? await store.undoPendingCurveDeletion() }
            } label: {
                Text(strings.bi("撤销", "Undo"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.onPrimary)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("curves_undo_delete_button")

            Button {
                store.dismissPendingDeletionBanner()
            } label: {
                Image(systemName: "xmark")
                    .foregroundStyle(theme.ink)
                    .hoyiTouchTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1.5))
    }

    // MARK: - List Pane

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(strings("ui_curves"))
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(filteredItems.count)/\(allLibraryItems.count)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            // M2 creation & import action toolbar
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    toolbarActionButton(
                        title: strings.bi("新建曲线", "New Curve"),
                        systemImage: "plus.circle.fill",
                        primary: true
                    ) {
                        customEditorRequest = CustomEditorRequest(original: nil, prefill: nil)
                    }
                    .accessibilityIdentifier("curves_new_custom_button")

                    toolbarActionButton(
                        title: strings.bi("新建序列", "New Sequence"),
                        systemImage: "list.bullet.rectangle.portrait",
                        primary: false
                    ) {
                        sequenceEditorRequest = SequenceEditorRequest(original: nil)
                    }
                    .accessibilityIdentifier("curves_new_sequence_button")

                    toolbarActionButton(
                        title: strings.bi("导入", "Import"),
                        systemImage: "qrcode.viewfinder",
                        primary: false
                    ) {
                        showImportSheet = true
                    }
                    .accessibilityIdentifier("curves_import_button")
                }
            }

            // Search input (preserved across font-size changes & Split View resizes)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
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
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

            // Scope filter pills + sort selector
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(LibraryScope.allCases) { scope in
                        let selected = selectedScope == scope
                        Button {
                            selectedScope = scope
                        } label: {
                            Text(scopeLabel(scope))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget()
                                .background(Capsule().fill(selected ? theme.primary : theme.surface))
                                .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }

                    Menu {
                        ForEach(SortOrder.allCases) { order in
                            Button {
                                sortOrder = order
                            } label: {
                                if sortOrder == order {
                                    Label(sortLabel(order), systemImage: "checkmark")
                                } else {
                                    Text(sortLabel(order))
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(sortLabel(sortOrder))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        }
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                        .background(Capsule().fill(theme.selected))
                        .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                    }
                    .accessibilityIdentifier("curves_sort_menu")
                }
            }

            // Category filter pills (applicable to factory/custom curves)
            if selectedScope != .sequences {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categories, id: \.id) { category in
                            let selected = selectedCategory == category.id
                            Button {
                                selectedCategory = category.id
                            } label: {
                                Text(strings(category.key))
                                    .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                    .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                    .padding(.horizontal, 14)
                                    .hoyiTouchTarget()
                                    .background(Capsule().fill(selected ? theme.primary : theme.surface))
                                    .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if decision.twoPaneAllowed {
                ScrollView {
                    curveListRows
                }
            } else {
                curveListRows
            }
        }
    }

    private var curveListRows: some View {
        LazyVStack(spacing: 8) {
            if filteredItems.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "tray")
                        .font(.system(size: 24))
                        .foregroundStyle(theme.muted)
                    Text(strings.bi("没有匹配的曲线或序列", "No matching curves or sequences"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }

            ForEach(filteredItems, id: \.id) { item in
                let isActive = store.activeCurveId == item.id
                let isInspected = inspectedItem?.id == item.id
                let assignedSlots = Array(PresetSlots.userFacingSlots).filter { store.quickSlotCurveIds[$0] == item.id }
                let usageCount = store.curveUsageStatsById[item.id]?.count ?? 0

                Button {
                    inspectedItemId = item.id
                } label: {
                    HStack(spacing: 12) {
                        itemMiniPreview(item)
                            .frame(width: 68, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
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
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if !assignedSlots.isEmpty {
                            Text(assignedSlots.map { "S\($0)" }.joined(separator: " "))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(theme.selected))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(isInspected ? theme.selected : theme.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.cardRadius)
                            .stroke(isInspected ? theme.primary : theme.border, lineWidth: isInspected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("curve_row_\(item.id)")
            }
        }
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

        return VStack(alignment: .leading, spacing: 14) {
            if let factory = item.factoryCurve {
                factoryDetailSection(factory, item: item, isActive: isActive, stats: stats)
            } else if let custom = item.customDocument {
                customDetailSection(custom, item: item, isActive: isActive, stats: stats)
            } else if let sequence = item.sequenceDocument {
                sequenceDetailSection(sequence, item: item, isActive: isActive, stats: stats)
            }

            // Primary Select Active Curve / Sequence action
            Button {
                Task { await store.selectCurve(id: item.id) }
            } label: {
                Text(isActive ? strings.bi("已设为当前冲煮方案", "Selected as Active") : strings("home_curve_select"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(isActive ? theme.ink : theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(isActive ? theme.selected : theme.primary))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("curve_select_active_button")

            // Quick Slots 1–4 binding (PresetSlots.userFacingSlots)
            VStack(alignment: .leading, spacing: 8) {
                Text(strings("curve_assign_slot"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)

                HStack(spacing: 8) {
                    ForEach(Array(PresetSlots.userFacingSlots), id: \.self) { slot in
                        let assignedHere = store.quickSlotCurveIds[slot] == item.id
                        Button {
                            Task {
                                await store.bindQuickSlot(slot, toCurveId: assignedHere ? nil : item.id)
                            }
                        } label: {
                            Text("S\(slot)")
                                .hoyiTypography(.action, weightOverride: assignedHere ? 700 : 500)
                                .foregroundStyle(assignedHere ? theme.onPrimary : theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(assignedHere ? theme.primary : theme.page))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(assignedHere ? theme.primary : theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(strings("curve_choose_slot")) \(slot)")
                    }
                }
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    private func factoryDetailSection(
        _ curve: FactoryCurve,
        item: CurveLibraryItem,
        isActive: Bool,
        stats: CurveUsageStats?
    ) -> some View {
        let proofPassed = store.isWireProofValid(for: curve, scaleConnected: false, slot: 7)
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(curve.name)
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    Text("\(curve.id) · \(curve.category.uppercased())")
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.page, text: theme.muted)
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: proofPassed ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(proofPassed ? theme.success : theme.alarm)
                    Text(proofPassed
                        ? strings("curve_details_proof_available")
                        : strings.bi("报文校验未通过", "Wire proof check failed"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
            }

            FactoryCurveSparklineView(curve: curve, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                paramTile(label: strings("task_chart_temperature"), value: "\(curve.temperatureC) °C", color: theme.temperature)
                paramTile(label: strings.bi("总水量", "Water"), value: "\(curve.flowMl) ml", color: theme.water)
                paramTile(label: strings.bi("预浸泡", "Preinfusion"), value: "\(curve.preinfusionSeconds) s", color: theme.flow)
                paramTile(label: strings.bi("目标重量", "Target Wt"), value: curve.weightTenthsGram > 0 ? String(format: "%.1f g", Double(curve.weightTenthsGram) / 10.0) : "—", color: theme.weight)
            }

            if !curve.tips.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(curve.tips)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.muted)
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(0..<min(max(curve.segmentCount, 1), 4), id: \.self) { index in
                    let stageColor = theme.stageColors[index % theme.stageColors.count]
                    let isFlow = curve.variableFlowLogic && index > 0
                    let unit = isFlow ? "ml/s" : "bar"
                    let targetValue = String(format: "%.1f %@", Double(curve.targets[index]) / 10.0, unit)
                    HStack {
                        Circle().fill(stageColor).frame(width: 8, height: 8)
                        Text(strings.bi("阶段 \(index + 1)", "Stage \(index + 1)"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                        Spacer()
                        Text("\(targetValue) · \(curve.segmentFlowMl[index]) ml")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                }
            }

            Button {
                customEditorRequest = CustomEditorRequest(original: nil, prefill: convertFactoryToCustomDraft(curve))
            } label: {
                Label(strings.bi("复制为自定义曲线", "Duplicate as Custom"), systemImage: "doc.on.doc")
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private func customDetailSection(
        _ doc: CustomCurveDocument,
        item: CurveLibraryItem,
        isActive: Bool,
        stats: CurveUsageStats?
    ) -> some View {
        let executable = CustomCurveAdapter.profile(doc, scaleConnected: false, slot: 7) != nil
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(doc.name)
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    badgePill(doc.controlMode.rawValue.uppercased(), fill: theme.selected, text: theme.ink)
                    if let cat = doc.category {
                        badgePill(cat, fill: theme.page, text: theme.muted)
                    }
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.page, text: theme.muted)
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: executable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(executable ? theme.success : theme.alarm)
                    Text(executable
                        ? strings.bi("符合槽位 7 校验规则（待真机验收）", "Slot-7 policy valid (pending hardware test)")
                        : strings.bi("仅只读预览，不符合启动限制", "Read-only preview; start policy blocked"))
                        .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
            }

            CustomCurveSparklineView(document: doc, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))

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
                        Label(strings.bi("编辑", "Edit"), systemImage: "pencil")
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    shareSheetRequest = ShareSheetRequest(item: item)
                } label: {
                    Label(strings.bi("分享", "Share"), systemImage: "square.and.arrow.up")
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("curves_share_button")

                Button {
                    pendingDeleteItem = item
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(theme.alarm)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(strings.bi("删除自定义曲线", "Delete Custom Curve"))
            }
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

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(seq.name)
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                HStack(spacing: 8) {
                    badgePill(seq.isPreset ? strings.bi("只读预设", "Read-Only Preset") : strings.bi("自定义序列", "User Sequence"), fill: theme.selected, text: theme.ink)
                    badgePill(seq.mode == .autoPour ? "AUTO_POUR" : "CUSTOM_GROUP", fill: theme.page, text: theme.muted)
                    if let stats, stats.count > 0 {
                        badgePill(strings.bi("已用 \(stats.count) 次", "Used ×\(stats.count)"), fill: theme.page, text: theme.muted)
                    }
                }
            }

            if highPressure {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(theme.alarm)
                    Text(strings.bi(
                        "高压通道效应警告：序列包含 > 2.0 bar 非流量压力段。",
                        "High-pressure channeling warning: sequence includes non-flow stage > 2.0 bar."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1.5))
            }

            SequenceTimelinePreviewView(document: seq, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 130)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.page))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                paramTile(label: strings.bi("轮数", "Runs"), value: "\(runs.count)", color: theme.primary)
                paramTile(label: strings.bi("总水量", "Water"), value: "\(totalMl) ml", color: theme.water)
                paramTile(label: strings("task_chart_temperature"), value: "\(runs.first?.desiredTemperatureC ?? 93) °C", color: theme.temperature)
                paramTile(label: strings.bi("总时长", "Time"), value: "~\(totalSec) s", color: theme.flow)
            }

            if let note = CurveSequenceCatalog.preparationNote(for: seq) ?? seq.brewNote {
                Text(note)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Button {
                    sequenceEditorRequest = SequenceEditorRequest(original: seq)
                } label: {
                    Label(
                        seq.isPreset ? strings.bi("查看 / 复制", "Inspect / Duplicate") : strings.bi("编辑", "Edit"),
                        systemImage: seq.isPreset ? "doc.on.doc" : "pencil"
                    )
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    shareSheetRequest = ShareSheetRequest(item: item)
                } label: {
                    Label(strings.bi("分享", "Share"), systemImage: "square.and.arrow.up")
                        .hoyiTypography(.action, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("curves_share_button")

                if seq.isUserEditable {
                    Button {
                        pendingDeleteItem = item
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(theme.alarm)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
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
            RoundedRectangle(cornerRadius: 4).fill(theme.page)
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

    private func toolbarActionButton(title: String, systemImage: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                .foregroundStyle(primary ? theme.onPrimary : theme.ink)
                .padding(.horizontal, 12)
                .hoyiTouchTarget()
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(primary ? theme.primary : theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(primary ? theme.primary : theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func badgePill(_ text: String, fill: Color, text textColor: Color) -> some View {
        Text(text)
            .hoyiTypography(.navBottomLabel, weightOverride: 700)
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(fill))
    }

    private func paramTile(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(color)
            Text(value)
                .hoyiTypography(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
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

/// Pure SwiftUI `Canvas` sparkline rendering factory curve stages using locked semantic colors.
struct FactoryCurveSparklineView: View {
    let curve: FactoryCurve
    var showAxes: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let planned = FactoryCurveSparklinePlanner.points(for: curve)
        let drawAxes = showAxes
        let borderColor = theme.border
        let flowColor = theme.flow
        let pressureColor = theme.pressure

        Canvas { context, size in
            let inset: CGFloat = drawAxes ? 8 : 3
            let plotRect = CGRect(
                x: inset,
                y: inset,
                width: max(size.width - inset * 2, 1),
                height: max(size.height - inset * 2, 1)
            )

            if drawAxes {
                for step in 0...2 {
                    let y = plotRect.minY + plotRect.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plotRect.minX, y: y))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    context.stroke(grid, with: .color(borderColor), lineWidth: 0.75)
                }
            }

            guard !planned.isEmpty else { return }
            let grouped = Dictionary(grouping: planned, by: \.stageIndex)
            for stageIndex in grouped.keys.sorted() {
                guard let segment = grouped[stageIndex], segment.count >= 2 else { continue }
                var path = Path()
                for (offset, pt) in segment.enumerated() {
                    let px = plotRect.minX + CGFloat(pt.x) * plotRect.width
                    let py = plotRect.maxY - CGFloat(pt.y) * plotRect.height
                    if offset == 0 {
                        path.move(to: CGPoint(x: px, y: py))
                    } else {
                        path.addLine(to: CGPoint(x: px, y: py))
                    }
                }
                let strokeColor = segment.first?.isFlow == true ? flowColor : pressureColor
                context.stroke(
                    path,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: drawAxes ? 3 : 2, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}
