import HoyiData
import HoyiPresentation
import SwiftUI

// MARK: - Add Bean Batch Sheet

struct AddBeanBatchSheet: View {
    let store: AppShellStore
    let prefillProposal: DomainBeanProposal?
    let customCommitAction: ((BeanBatch) async throws -> Void)?
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var useExistingBean: Bool
    @State private var selectedExistingBeanId: String
    @State private var beanName: String
    @State private var weightGrams: String
    @State private var customBatchId: String
    @State private var roastedDateISO: String
    @State private var purchasedDateISO: String
    @State private var openedDateISO: String
    @State private var initialGrind: String
    @State private var initialGrindBaseline: String
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    init(
        store: AppShellStore,
        prefillProposal: DomainBeanProposal? = nil,
        customCommitAction: ((BeanBatch) async throws -> Void)? = nil,
        onSaved: @escaping (String) -> Void
    ) {
        self.store = store
        self.prefillProposal = prefillProposal
        self.customCommitAction = customCommitAction
        self.onSaved = onSaved

        let isAddToExisting = prefillProposal?.operation == "add_batch_to_bean"
            && !(prefillProposal?.beanId?.isEmpty ?? true)
        let prefillGrind = InitialReferenceGrindFieldView.sanitize(prefillProposal?.lastGrind ?? "")
        _useExistingBean = State(initialValue: isAddToExisting)
        _selectedExistingBeanId = State(initialValue: prefillProposal?.beanId ?? "")
        _beanName = State(initialValue: prefillProposal?.beanName ?? "")
        _weightGrams = State(initialValue: prefillProposal?.initialMg.map(BeanQuantity.formatGrams) ?? "250")
        _customBatchId = State(initialValue: prefillProposal?.batchId ?? "")
        _roastedDateISO = State(initialValue: prefillProposal?.roastedOn ?? "")
        _purchasedDateISO = State(initialValue: prefillProposal?.purchasedOn ?? "")
        _openedDateISO = State(initialValue: prefillProposal?.openedOn ?? "")
        _initialGrind = State(initialValue: prefillGrind)
        _initialGrindBaseline = State(initialValue: prefillGrind)
    }

    private var existingBeans: [Bean] {
        var seen = Set<String>()
        return store.beanBalances.compactMap { balance in
            let bean = balance.batch.bean
            guard seen.insert(bean.id).inserted else { return nil }
            return bean
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var entryCupPreview: BeanCupEstimate.Estimate? {
        guard let initialMg = try? BeanQuantity.parseGrams(weightGrams), initialMg > 0 else {
            return nil
        }
        if useExistingBean, !selectedExistingBeanId.isEmpty {
            let meta = store.beanMetadataSnapshot.beans[selectedExistingBeanId]
            let dose = store.beanDoseLookup.resolveDose(beanId: selectedExistingBeanId, beanMeta: meta)
            return BeanCupEstimate.estimate(initialMg: initialMg, balanceMg: initialMg, dose: dose)
        }
        return BeanCupEstimate.estimateForEntry(
            initialMg: initialMg,
            defaultDoseMg: nil,
            brewStyle: nil
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if prefillProposal != nil {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.success)
                                .padding(.top, 2)
                            Text(strings.bi(
                                "已由 HOYI.AI 草稿预填，请核对重量、日期与豆款信息后点击右上角「保存」。",
                                "Prefilled from HOYI.AI draft. Review weight, dates, and details, then tap Save."
                            ))
                            .hoyiTypography(.caption, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(12)
                        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
                        .accessibilityIdentifier("beans_ai_draft_banner")
                    }

                    if let errorMessage {
                        inlineErrorBanner(errorMessage)
                    }

                    HoyiGroupedSection(title: strings("beans_identity")) {
                        if !existingBeans.isEmpty {
                            Picker(strings("beans_identity"), selection: $useExistingBean) {
                                Text(strings("beans_new_identity")).tag(false)
                                Text(strings("beans_existing_identity")).tag(true)
                            }
                            .pickerStyle(.segmented)
                            .frame(minHeight: 48)
                        }

                        if useExistingBean, !existingBeans.isEmpty {
                            Picker(strings("beans_existing_identity"), selection: $selectedExistingBeanId) {
                                ForEach(existingBeans, id: \.id) { bean in
                                    Text(bean.name).tag(bean.id)
                                }
                            }
                            .frame(minHeight: 48)
                        } else {
                            labeledTextField(
                                label: strings("beans_name"),
                                placeholder: strings.bi("例如：埃塞俄比亚 耶加雪菲", "e.g. Ethiopia Yirgacheffe"),
                                text: $beanName,
                                identifier: "beans_batch_name_field"
                            )
                        }

                        labeledTextField(
                            label: strings("beans_initial_input"),
                            placeholder: "250",
                            text: $weightGrams,
                            keyboard: .decimalPad,
                            identifier: "beans_batch_weight_field"
                        )

                        if let preview = entryCupPreview {
                            BeanCupEstimatePreviewRow(
                                estimate: preview,
                                mode: .entry,
                                identifier: "beans_entry_cups_preview"
                            )
                        }

                        labeledTextField(
                            label: strings.bi("批次编号（选填，留空自动生成）", "Batch ID (optional)"),
                            placeholder: "batch-2026-01",
                            text: $customBatchId
                        )
                    }

                    HoyiGroupedSection(title: strings("beans_dates_optional")) {
                        dateFieldRow(label: strings.bi("烘焙日期", "Roasted"), text: $roastedDateISO)
                        dateFieldRow(label: strings("beans_purchased"), text: $purchasedDateISO)
                        dateFieldRow(label: strings("beans_opened"), text: $openedDateISO)
                    }
                    .hoyiTypeBoundary()

                    HoyiGroupedSection(title: HoyiV010Strings.string("bean_initial_reference_grind_label", language: strings.language)) {
                        InitialReferenceGrindFieldView(
                            text: $initialGrind,
                            language: strings.language,
                            identifier: "beans_add_initial_grind_field"
                        )
                    }
                    .hoyiTypeBoundary()
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("beans_entry_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("beans_cancel")) { dismiss() }
                        .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings.bi("保存", "Save")) {
                        Task { await saveBatch() }
                    }
                    .disabled(isSaving)
                    .frame(minWidth: 48, minHeight: 48)
                    .accessibilityIdentifier("beans_batch_save_button")
                }
            }
            .onAppear {
                if selectedExistingBeanId.isEmpty, let first = existingBeans.first {
                    selectedExistingBeanId = first.id
                }
                if useExistingBean, !selectedExistingBeanId.isEmpty, initialGrind.isEmpty {
                    let existingGrind = InitialReferenceGrindFieldView.sanitize(
                        store.beanMetadataSnapshot.beans[selectedExistingBeanId]?.lastGrind ?? ""
                    )
                    initialGrind = existingGrind
                    initialGrindBaseline = existingGrind
                }
            }
            .onChange(of: selectedExistingBeanId) { _, nextId in
                guard useExistingBean, !nextId.isEmpty else { return }
                let existingGrind = InitialReferenceGrindFieldView.sanitize(
                    store.beanMetadataSnapshot.beans[nextId]?.lastGrind ?? ""
                )
                initialGrind = existingGrind
                initialGrindBaseline = existingGrind
            }
            .onChange(of: useExistingBean) { _, existing in
                if existing, !selectedExistingBeanId.isEmpty {
                    let existingGrind = InitialReferenceGrindFieldView.sanitize(
                        store.beanMetadataSnapshot.beans[selectedExistingBeanId]?.lastGrind ?? ""
                    )
                    initialGrind = existingGrind
                    initialGrindBaseline = existingGrind
                } else if !existing {
                    let prefillGrind = InitialReferenceGrindFieldView.sanitize(prefillProposal?.lastGrind ?? "")
                    initialGrind = prefillGrind
                    initialGrindBaseline = prefillGrind
                }
            }
        }
    }

    private func dateFieldRow(label: String, text: Binding<String>) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                TextField("yyyy-MM-dd", text: text)
                    .textFieldStyle(.plain)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .hoyiSurface(.inputField)
            }
            Button {
                text.wrappedValue = BeanCalendarDay.formatISO(epochDay: BeanCalendarDay.todayEpochDay())
            } label: {
                Text(strings.bi("今天", "Today"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .padding(.top, 18)
        }
    }

    private func saveBatch() async {
        let initialMg: Int64
        do {
            initialMg = try BeanQuantity.parseGrams(weightGrams)
        } catch {
            errorMessage = strings("beans_bad_quantity")
            return
        }
        guard initialMg > 0 else {
            errorMessage = strings("beans_positive_quantity")
            return
        }

        let bean: Bean
        if useExistingBean, let existing = existingBeans.first(where: { $0.id == selectedExistingBeanId }) {
            bean = existing
        } else {
            let trimmedName = beanName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty, trimmedName.utf16.count <= BeanInventoryStore.maxTextLengthUTF16 else {
                errorMessage = strings("beans_name_required")
                return
            }
            let beanId = "bean-\(UUID().uuidString.lowercased())"
            bean = Bean(id: beanId, name: trimmedName)
        }

        func parseOptionalDate(_ raw: String) throws -> Int64? {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return nil }
            guard let parsed = BeanCalendarDay.parseISO(trimmed) else {
                throw BeanMetadataError.invalidArgument(strings("beans_bad_date"))
            }
            return parsed
        }

        let roasted: Int64?
        let purchased: Int64?
        let opened: Int64?
        do {
            roasted = try parseOptionalDate(roastedDateISO)
            purchased = try parseOptionalDate(purchasedDateISO)
            opened = try parseOptionalDate(openedDateISO)
        } catch {
            errorMessage = strings("beans_bad_date")
            return
        }

        let trimmedBatchId = customBatchId.trimmingCharacters(in: .whitespacesAndNewlines)
        let batchId = trimmedBatchId.isEmpty
            ? "batch-\(UUID().uuidString.lowercased())"
            : trimmedBatchId

        let batch = BeanBatch(
            id: batchId,
            bean: bean,
            initialMg: initialMg,
            purchasedOnEpochDay: purchased,
            roastedOnEpochDay: roasted,
            openedOnEpochDay: opened
        )

        let cleanedInitialGrind = InitialReferenceGrindFieldView.sanitize(initialGrind)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldPersistGrind: Bool = {
            if useExistingBean || customCommitAction != nil {
                return cleanedInitialGrind != initialGrindBaseline.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return !cleanedInitialGrind.isEmpty
        }()

        isSaving = true
        defer { isSaving = false }
        do {
            if let customCommitAction {
                try await customCommitAction(batch)
                if shouldPersistGrind {
                    try await store.updateBeanMetadata(beanId: bean.id) { current in
                        var next = current
                        next.lastGrind = cleanedInitialGrind
                        return next
                    }
                }
            } else {
                _ = try await store.addBeanBatch(batch: batch)
                if shouldPersistGrind {
                    try await store.updateBeanMetadata(beanId: bean.id) { current in
                        var next = current
                        next.lastGrind = cleanedInitialGrind
                        return next
                    }
                }
            }
            onSaved(batchId)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Adjust Stock Sheet (`ADD` / `CONSUME` / `ADJUST`)

enum BeanStockAdjustMode: String, CaseIterable, Identifiable {
    case add = "ADD"
    case consume = "CONSUME"
    case adjust = "ADJUST"

    var id: String { rawValue }
}

struct AdjustBeanStockSheet: View {
    let store: AppShellStore
    let balance: BatchBalance
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var mode: BeanStockAdjustMode = .adjust
    @State private var gramsInput: String = ""
    @State private var reason: String = ""
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    private var previewDeltaMg: Int64? {
        guard let amountMg = try? BeanQuantity.parseGrams(gramsInput) else { return nil }
        switch mode {
        case .add:
            return amountMg > 0 ? amountMg : nil
        case .consume:
            return amountMg > 0 ? -amountMg : nil
        case .adjust:
            let delta = amountMg - balance.balanceMg
            return delta
        }
    }

    private var previewAfterMg: Int64? {
        guard let delta = previewDeltaMg else { return nil }
        let (sum, overflow) = balance.balanceMg.addingReportingOverflow(delta)
        return overflow ? nil : sum
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        inlineErrorBanner(errorMessage)
                    }

                    HoyiGroupedSection(
                        title: balance.batch.bean.name,
                        footer: strings("beans_adjust_hint")
                    ) {
                        Text(strings.format("beans_balance", BeanQuantity.formatGrams(balance.balanceMg)))
                            .hoyiNumericReadout(.auxiliary, weightOverride: 500, rounded: false)
                            .foregroundStyle(theme.muted)

                        Picker(strings("beans_adjust"), selection: $mode) {
                            Text(strings("beans_event_add")).tag(BeanStockAdjustMode.add)
                            Text(strings("beans_event_consume")).tag(BeanStockAdjustMode.consume)
                            Text(strings("beans_event_adjust")).tag(BeanStockAdjustMode.adjust)
                        }
                        .pickerStyle(.segmented)
                        .frame(minHeight: 48)
                        .onChange(of: mode) { _, newMode in
                            if newMode == .adjust {
                                gramsInput = BeanQuantity.formatGrams(balance.balanceMg)
                            } else {
                                gramsInput = ""
                            }
                        }

                        labeledTextField(
                            label: mode == .adjust
                                ? strings.bi("实际剩余重量（g）", "Actual remaining (g)")
                                : (mode == .add ? strings.bi("补入克数（g）", "Grams to add (g)") : strings.bi("消耗克数（g）", "Grams consumed (g)")),
                            placeholder: mode == .adjust ? BeanQuantity.formatGrams(balance.balanceMg) : "18",
                            text: $gramsInput,
                            keyboard: .decimalPad
                        )

                        if let delta = previewDeltaMg, let after = previewAfterMg {
                            let signedDelta = delta > 0 ? "+\(BeanQuantity.formatGrams(delta))" : BeanQuantity.formatGrams(delta)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(strings.bi("变动预览", "Preview"))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                Text("\(BeanQuantity.formatGrams(balance.balanceMg)) g → \(BeanQuantity.formatGrams(after)) g (\(signedDelta) g)")
                                    .hoyiNumericReadout(.action, weightOverride: 700)
                                    .foregroundStyle(after >= 0 ? theme.ink : theme.alarm)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .hoyiSurface(.innerCell)
                        }

                        labeledTextField(
                            label: strings("beans_reason"),
                            placeholder: defaultReasonPlaceholder,
                            text: $reason
                        )
                    }
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("beans_adjust"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("beans_cancel")) { dismiss() }
                        .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings("beans_confirm_adjust")) {
                        Task { await commitAdjustment() }
                    }
                    .disabled(isSaving)
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .onAppear {
                if gramsInput.isEmpty {
                    gramsInput = BeanQuantity.formatGrams(balance.balanceMg)
                }
            }
        }
    }

    private var defaultReasonPlaceholder: String {
        switch mode {
        case .add: return strings.bi("如：补货、合并袋装", "e.g. restock, bag merge")
        case .consume: return strings.bi("如：手冲、杯测损耗", "e.g. pour-over, cupping")
        case .adjust: return strings.bi("如：电子秤复称盘点", "e.g. scale recount")
        }
    }

    private func commitAdjustment() async {
        guard let delta = previewDeltaMg else {
            errorMessage = strings("beans_bad_quantity")
            return
        }
        guard delta != 0 else {
            errorMessage = strings("beans_no_change")
            return
        }
        guard let after = previewAfterMg, after >= 0 else {
            errorMessage = strings("dose_insufficient_stock")
            return
        }
        let cleanedReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedReason.isEmpty else {
            errorMessage = strings("beans_reason_required")
            return
        }

        let taggedReason = cleanedReason
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await store.adjustBeanBatch(
                batchId: balance.batch.id,
                deltaMg: delta,
                reason: taggedReason
            )
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Edit v3 Bean / Batch Metadata Sheet

struct EditBeanMetadataSheet: View {
    let store: AppShellStore
    let balance: BatchBalance
    let prefillProposal: DomainBeanProposal?
    let customCommitAction: (
        (_ beanEdit: @escaping @Sendable (BeanMetadata) -> BeanMetadata,
         _ batchEdit: @escaping @Sendable (BatchMetadata) -> BatchMetadata) async throws -> Void
    )?
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selectedSection: Int = 0
    @State private var didLoadInitialValues: Bool = false
    @State private var proposedDefaultCurveId: String?
    // Bean fields
    @State private var displayName: String = ""
    @State private var roaster: String = ""
    @State private var country: String = ""
    @State private var region: String = ""
    @State private var farm: String = ""
    @State private var altitude: String = ""
    @State private var process: String = ""
    @State private var variety: String = ""
    @State private var roastLevel: String = ""
    @State private var agtronText: String = ""
    @State private var restDaysText: String = ""
    @State private var peakDaysText: String = ""
    @State private var brewStyle: String = ""
    @State private var defaultDoseText: String = ""
    @State private var lastGrind: String = ""
    @State private var flavorNotes: String = ""
    @State private var rating: Int?
    @State private var brewNotes: String = ""
    @State private var pinned: Bool = false

    // Batch fields
    @State private var lotCode: String = ""
    @State private var roastedOnOverride: String = ""
    @State private var roastedOnCleared: Bool = false
    @State private var openedOn: String = ""
    @State private var openedOnCleared: Bool = false
    @State private var priceText: String = ""
    @State private var currency: String = BeanMetadataStore.defaultCurrency
    @State private var storageStatus: String = BeanMetadataStore.statusStock
    @State private var archived: Bool = false
    @State private var remark: String = ""

    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    init(
        store: AppShellStore,
        balance: BatchBalance,
        prefillProposal: DomainBeanProposal? = nil,
        customCommitAction: (
            (_ beanEdit: @escaping @Sendable (BeanMetadata) -> BeanMetadata,
             _ batchEdit: @escaping @Sendable (BatchMetadata) -> BatchMetadata) async throws -> Void
        )? = nil,
        onSaved: @escaping () -> Void
    ) {
        self.store = store
        self.balance = balance
        self.prefillProposal = prefillProposal
        self.customCommitAction = customCommitAction
        self.onSaved = onSaved
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(strings("bean_v3_edit_scope"), selection: $selectedSection) {
                    Text(strings.bi("豆款档案", "Bean Profile")).tag(0)
                    Text(strings.bi("批次与价格", "Batch & Price")).tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if prefillProposal != nil {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(theme.success)
                                    .padding(.top, 2)
                                Text(strings.bi(
                                    "已由 HOYI.AI 草稿预填豆款/批次更新，请核对后点击右上角「保存」生效。",
                                    "Prefilled from HOYI.AI bean profile draft. Review fields and tap Save to apply."
                                ))
                                .hoyiTypography(.caption, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(12)
                            .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
                            .accessibilityIdentifier("beans_edit_ai_draft_banner")
                        }

                        if let errorMessage {
                            inlineErrorBanner(errorMessage)
                        }

                        if selectedSection == 0 {
                            beanFields
                        } else {
                            batchFields
                        }
                    }
                    .padding(16)
                    .hoyiReadableContentWidth(enabled: true)
                }
            }
            .background(theme.page)
            .navigationTitle(strings("bean_v3_edit_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("beans_cancel")) { dismiss() }
                        .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings.bi("保存", "Save")) {
                        Task { await saveProfile() }
                    }
                    .disabled(isSaving)
                    .frame(minWidth: 48, minHeight: 48)
                    .accessibilityIdentifier("beans_edit_save_button")
                }
            }
            .onAppear(perform: loadInitialValues)
        }
    }

    private var beanFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            HoyiGroupedSection(title: strings.bi("基础与产地", "Identity & Origin")) {
                labeledTextField(
                    label: strings.bi("展示别名", "Display Name"),
                    placeholder: balance.batch.bean.name,
                    text: $displayName
                )
                labeledTextField(label: strings("bean_v3_roaster"), placeholder: strings("bean_v3_roaster_hint"), text: $roaster)

                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_country"), placeholder: strings("bean_v3_country_hint"), text: $country)
                    labeledTextField(label: strings("bean_v3_region"), placeholder: strings("bean_v3_region_hint"), text: $region)
                }
                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_farm"), placeholder: strings("bean_v3_farm_hint"), text: $farm)
                    labeledTextField(label: strings("bean_v3_altitude"), placeholder: strings("bean_v3_altitude_hint"), text: $altitude)
                }
                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_process"), placeholder: strings("bean_v3_process_hint"), text: $process)
                    labeledTextField(label: strings("bean_v3_variety"), placeholder: strings("bean_v3_variety_hint"), text: $variety)
                }
                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_roast_level"), placeholder: strings("bean_v3_roast_light"), text: $roastLevel)
                    labeledTextField(label: strings("bean_v3_agtron"), placeholder: strings("bean_v3_agtron_hint"), text: $agtronText, keyboard: .numberPad)
                }
            }

            HoyiGroupedSection(title: strings.bi("冲煮与养豆参数", "Brew & Resting")) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings("bean_v3_brew_style"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Picker(strings("bean_v3_brew_style"), selection: $brewStyle) {
                        Text(strings.bi("不限", "Any")).tag("")
                        Text(strings("bean_v3_brew_style_esp")).tag(BeanMetadataStore.styleEsp)
                        Text(strings("bean_v3_brew_style_hand")).tag(BeanMetadataStore.styleHand)
                        Text(strings("bean_v3_brew_style_omni")).tag(BeanMetadataStore.styleOmni)
                    }
                    .pickerStyle(.segmented)
                    .frame(minHeight: 48)
                }

                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_rest_days"), placeholder: "7", text: $restDaysText, keyboard: .numberPad)
                    labeledTextField(label: strings("bean_v3_peak_days"), placeholder: "30", text: $peakDaysText, keyboard: .numberPad)
                }
                labeledTextField(label: strings("bean_v3_default_dose"), placeholder: "18", text: $defaultDoseText, keyboard: .decimalPad)

                InitialReferenceGrindFieldView(
                    text: $lastGrind,
                    language: strings.language,
                    identifier: "beans_edit_initial_grind_field"
                )

                if let editEstimate = computedEditCupEstimate {
                    BeanCupEstimatePreviewRow(
                        estimate: editEstimate,
                        mode: .editBatch,
                        identifier: "beans_edit_cups_preview"
                    )
                }

                labeledTextField(label: strings("beans_flavor"), placeholder: strings("beans_flavor_hint"), text: $flavorNotes)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(strings("bean_v3_rating"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Spacer()
                        if rating != nil {
                            Button(strings("bean_v3_rating_clear")) {
                                rating = nil
                            }
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.primary)
                            .frame(minWidth: 48, minHeight: 48)
                        }
                    }
                    HStack(spacing: 8) {
                        ForEach(1...5, id: \.self) { star in
                            Button {
                                rating = star
                            } label: {
                                Image(systemName: (rating ?? 0) >= star ? "star.fill" : "star")
                                    .font(.system(size: 20, weight: .regular))
                                    .foregroundStyle((rating ?? 0) >= star ? theme.preheatAmber : theme.muted)
                                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiChrome)
                        }
                        Spacer()
                    }
                }

                HoyiHairlineDivider()

                Toggle(strings.bi("置顶豆款", "Pin Bean"), isOn: $pinned)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .tint(theme.switchOn)
                    .frame(minHeight: 48)

                VStack(alignment: .leading, spacing: 4) {
                    Text(strings("bean_v3_brew_notes"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextEditor(text: $brewNotes)
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                        .frame(minHeight: 96)
                        .padding(6)
                        .scrollContentBackground(.hidden)
                        .hoyiSurface(.inputField)
                }
            }
        }
    }

    private var batchFields: some View {
        VStack(alignment: .leading, spacing: 14) {
            HoyiGroupedSection(title: strings.bi("批次与成本", "Batch & Cost")) {
                labeledTextField(label: strings("bean_v3_lot_code"), placeholder: strings("bean_v3_lot_code_hint"), text: $lotCode)

                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_price"), placeholder: strings("bean_v3_price_hint"), text: $priceText, keyboard: .decimalPad)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(strings.bi("币种", "Currency"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Picker(strings.bi("币种", "Currency"), selection: $currency) {
                            Text("CNY").tag("CNY")
                            Text("USD").tag("USD")
                            Text("EUR").tag("EUR")
                            Text("JPY").tag("JPY")
                        }
                        .frame(minHeight: 48)
                        .frame(maxWidth: .infinity)
                        .hoyiSurface(.inputField)
                    }
                    .frame(width: 100)
                }

                if let previewCost = computedPreviewCost {
                    let perGram = String(format: "%.2f", previewCost.pricePerGramYuan)
                    let previewText: String = {
                        if let perCup = previewCost.costPerCupYuan, let dose = previewCost.doseMg {
                            return "\(previewCost.currency) \(perGram)/g · \(String(format: "%.2f", perCup))/\(strings.bi("杯", "cup")) (\(BeanQuantity.formatGrams(dose)) g)"
                        }
                        return "\(previewCost.currency) \(perGram)/g"
                    }()
                    Text(previewText)
                        .hoyiNumericReadout(.auxiliary, weightOverride: 500, rounded: false)
                        .foregroundStyle(theme.primary)
                }

                if let editEstimate = computedEditCupEstimate {
                    BeanCupEstimatePreviewRow(
                        estimate: editEstimate,
                        mode: .editBatch,
                        identifier: "beans_edit_batch_cups_preview"
                    )
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(strings("bean_v3_storage_status"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Picker(strings("bean_v3_storage_status"), selection: $storageStatus) {
                        Text(strings("bean_v3_status_stock")).tag(BeanMetadataStore.statusStock)
                        Text(strings("bean_v3_status_chilled")).tag(BeanMetadataStore.statusChilled)
                        Text(strings("bean_v3_status_frozen")).tag(BeanMetadataStore.statusFrozen)
                        Text(strings("bean_v3_status_transit")).tag(BeanMetadataStore.statusTransit)
                        Text(strings("bean_v3_status_done")).tag(BeanMetadataStore.statusDone)
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, 12)
                    .hoyiSurface(.inputField)
                    .onChange(of: storageStatus) { _, newValue in
                        if newValue == BeanMetadataStore.statusDone || newValue == BeanMetadataStore.statusFrozen {
                            archived = true
                        } else if newValue == BeanMetadataStore.statusStock {
                            archived = false
                        }
                    }
                }

                HoyiHairlineDivider()

                Toggle(strings("beans_archive_batch"), isOn: $archived)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .tint(theme.switchOn)
                    .frame(minHeight: 48)
            }

            HoyiGroupedSection(title: strings.bi("日期与备注", "Dates & Remark")) {
                labeledTextField(label: strings("bean_v3_roast_date_edit"), placeholder: "yyyy-MM-dd", text: $roastedOnOverride)
                    .onChange(of: roastedOnOverride) { _, newValue in
                        if !newValue.isEmpty { roastedOnCleared = false }
                    }
                HStack(spacing: 8) {
                    Button {
                        roastedOnOverride = BeanCalendarDay.formatISO(epochDay: BeanCalendarDay.todayEpochDay())
                        roastedOnCleared = false
                    } label: {
                        Text(strings("bean_v3_roast_date_today"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))

                    Button {
                        roastedOnOverride = ""
                        roastedOnCleared = true
                    } label: {
                        Text(strings("bean_v3_roast_date_clear"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                    Spacer()
                }

                HoyiHairlineDivider()

                labeledTextField(label: strings("beans_opened"), placeholder: "yyyy-MM-dd", text: $openedOn)
                    .onChange(of: openedOn) { _, newValue in
                        if !newValue.isEmpty { openedOnCleared = false }
                    }
                HStack(spacing: 8) {
                    Button {
                        openedOn = BeanCalendarDay.formatISO(epochDay: BeanCalendarDay.todayEpochDay())
                        openedOnCleared = false
                    } label: {
                        Text(strings("beans_opened_today"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))

                    Button {
                        openedOn = ""
                        openedOnCleared = true
                    } label: {
                        Text(strings("beans_opened_clear"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                    Spacer()
                }

                HoyiHairlineDivider()

                labeledTextField(label: strings("bean_v3_remark"), placeholder: strings("bean_v3_remark_hint"), text: $remark)
            }
        }
    }

    private var computedPreviewCost: BeanCostInfo? {
        guard let priceCents = parsePriceCents(priceText), priceCents > 0 else { return nil }
        let tempBatch = BatchMetadata(priceCents: priceCents, currency: currency)
        let doseMg = try? BeanQuantity.parseGrams(defaultDoseText)
        let tempBean = BeanMetadata(defaultDoseMg: doseMg)
        return BeanMetadataStore.beanCost(batch: balance.batch, beanMeta: tempBean, batchMeta: tempBatch, doseMg: doseMg)
    }

    private var computedEditCupEstimate: BeanCupEstimate.Estimate? {
        let parsedDose = try? BeanQuantity.parseGrams(defaultDoseText)
        return BeanCupEstimate.estimateForEditBatch(
            initialMg: balance.batch.initialMg,
            balanceMg: balance.balanceMg,
            defaultDoseMg: parsedDose,
            brewStyle: brewStyle,
            beanId: balance.batch.bean.id,
            lookup: store.beanDoseLookup
        )
    }

    private func loadInitialValues() {
        guard !didLoadInitialValues else { return }
        didLoadInitialValues = true

        let bean = store.beanMetadataSnapshot.beans[balance.batch.bean.id] ?? BeanMetadata()
        let batch = store.beanMetadataSnapshot.batches[balance.batch.id] ?? BatchMetadata()

        displayName = bean.displayName
        roaster = bean.roaster
        country = bean.country
        region = bean.region
        farm = bean.farm
        altitude = bean.altitude
        process = bean.process
        variety = bean.variety
        roastLevel = bean.roastLevel
        agtronText = bean.agtron.map(String.init) ?? ""
        restDaysText = bean.restDays.map(String.init) ?? ""
        peakDaysText = bean.peakDays.map(String.init) ?? ""
        brewStyle = bean.brewStyle
        defaultDoseText = bean.defaultDoseMg.map(BeanQuantity.formatGrams) ?? ""
        lastGrind = bean.lastGrind
        flavorNotes = bean.flavorNotes
        rating = bean.rating
        brewNotes = bean.brewNotes
        pinned = bean.pinned

        lotCode = batch.lotCode
        roastedOnOverride = batch.roastedOnOverride
        roastedOnCleared = batch.roastedOnCleared
        openedOn = batch.openedOn
        openedOnCleared = batch.openedOnCleared
        priceText = batch.priceCents.map { String(format: "%.2f", Double($0) / 100.0) } ?? ""
        currency = batch.currency.isEmpty ? BeanMetadataStore.defaultCurrency : batch.currency
        storageStatus = batch.storageStatus.isEmpty
            ? (batch.archived ? BeanMetadataStore.statusDone : BeanMetadataStore.statusStock)
            : batch.storageStatus
        archived = batch.archived
        remark = batch.remark

        if let proposal = prefillProposal {
            if proposal.operation == "edit_bean_batch", proposal.editBaseline != nil {
                displayName = proposal.beanName == balance.batch.bean.name ? "" : proposal.beanName
                flavorNotes = proposal.flavorNotes ?? ""
                roaster = proposal.roaster ?? ""
                country = proposal.country ?? ""
                region = proposal.region ?? ""
                farm = proposal.farm ?? ""
                altitude = proposal.altitude ?? ""
                process = proposal.process ?? ""
                variety = proposal.variety ?? ""
                roastLevel = proposal.roastLevel ?? ""
                agtronText = proposal.agtron.map(String.init) ?? ""
                restDaysText = proposal.restDays.map(String.init) ?? ""
                peakDaysText = proposal.peakDays.map(String.init) ?? ""
                brewStyle = proposal.brewStyle ?? ""
                defaultDoseText = proposal.defaultDoseMg.map(BeanQuantity.formatGrams) ?? ""
                lastGrind = proposal.lastGrind ?? ""
                rating = proposal.rating
                brewNotes = proposal.brewNotes ?? ""
                if let v = proposal.defaultCurveId { proposedDefaultCurveId = v }
                lotCode = proposal.lotCode ?? ""
                if let v = proposal.roastedOn, !v.isEmpty {
                    roastedOnOverride = v
                    roastedOnCleared = false
                } else {
                    roastedOnOverride = ""
                    roastedOnCleared = true
                }
                if let v = proposal.openedOn, !v.isEmpty {
                    openedOn = v
                    openedOnCleared = false
                } else {
                    openedOn = ""
                    openedOnCleared = true
                }
                if let v = proposal.priceCents {
                    priceText = String(format: "%.2f", Double(v) / 100.0)
                    if let cur = proposal.currency, !cur.isEmpty {
                        currency = cur
                    }
                } else {
                    priceText = ""
                }
                if let v = proposal.storageStatus, !v.isEmpty {
                    storageStatus = v
                    if v == BeanMetadataStore.statusDone || v == BeanMetadataStore.statusFrozen {
                        archived = true
                    } else if v == BeanMetadataStore.statusStock {
                        archived = false
                    }
                }
                remark = proposal.remark ?? ""
            } else {
                if !proposal.beanName.isEmpty && proposal.beanName != balance.batch.bean.name {
                    displayName = proposal.beanName
                }
                if let v = proposal.flavorNotes { flavorNotes = v }
                if let v = proposal.roaster { roaster = v }
                if let v = proposal.country { country = v }
                if let v = proposal.region { region = v }
                if let v = proposal.farm { farm = v }
                if let v = proposal.altitude { altitude = v }
                if let v = proposal.process { process = v }
                if let v = proposal.variety { variety = v }
                if let v = proposal.roastLevel { roastLevel = v }
                if let v = proposal.agtron { agtronText = String(v) }
                if let v = proposal.restDays { restDaysText = String(v) }
                if let v = proposal.peakDays { peakDaysText = String(v) }
                if let v = proposal.brewStyle { brewStyle = v }
                if let v = proposal.defaultDoseMg { defaultDoseText = BeanQuantity.formatGrams(v) }
                if let v = proposal.lastGrind { lastGrind = v }
                if let v = proposal.rating { rating = v }
                if let v = proposal.brewNotes { brewNotes = v }
                if let v = proposal.defaultCurveId { proposedDefaultCurveId = v }
                if let v = proposal.lotCode { lotCode = v }
                if let v = proposal.roastedOn {
                    roastedOnOverride = v
                    roastedOnCleared = v.isEmpty
                }
                if let v = proposal.openedOn {
                    openedOn = v
                    openedOnCleared = v.isEmpty
                }
                if let v = proposal.priceCents {
                    priceText = String(format: "%.2f", Double(v) / 100.0)
                    if let cur = proposal.currency, !cur.isEmpty {
                        currency = cur
                    }
                }
                if let v = proposal.storageStatus, !v.isEmpty {
                    storageStatus = v
                    if v == BeanMetadataStore.statusDone || v == BeanMetadataStore.statusFrozen {
                        archived = true
                    } else if v == BeanMetadataStore.statusStock {
                        archived = false
                    }
                }
                if let v = proposal.remark { remark = v }
            }
        }
    }

    private func parseOptionalInt(_ raw: String, range: ClosedRange<Int>, errorKey: String) throws -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard let value = Int(trimmed), range.contains(value) else {
            throw BeanMetadataError.invalidArgument(strings(errorKey))
        }
        return value
    }

    private func parsePriceCents(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let doubleVal = Double(trimmed), doubleVal.isFinite, doubleVal >= 0 else { return nil }
        let cents = Int64((doubleVal * 100.0).rounded())
        guard (0...BeanMetadataStore.maxPriceCents).contains(cents) else { return nil }
        return cents
    }

    private func saveProfile() async {
        let agtron: Int?
        let restDays: Int?
        let peakDays: Int?
        let defaultDoseMg: Int64?
        let priceCents: Int64?

        do {
            agtron = try parseOptionalInt(agtronText, range: 1...BeanMetadataStore.maxAgtron, errorKey: "bean_v3_bad_agtron")
            restDays = try parseOptionalInt(restDaysText, range: 0...BeanMetadataStore.maxRestDays, errorKey: "bean_v3_bad_days")
            peakDays = try parseOptionalInt(peakDaysText, range: 0...BeanMetadataStore.maxPeakDays, errorKey: "bean_v3_bad_days")

            let doseTrimmed = defaultDoseText.trimmingCharacters(in: .whitespacesAndNewlines)
            if doseTrimmed.isEmpty {
                defaultDoseMg = nil
            } else {
                guard let parsed = try? BeanQuantity.parseGrams(doseTrimmed), parsed > 0, parsed <= BeanMetadataStore.maxDoseMg else {
                    throw BeanMetadataError.invalidArgument(strings("bean_v3_bad_dose"))
                }
                defaultDoseMg = parsed
            }

            let priceTrimmed = priceText.trimmingCharacters(in: .whitespacesAndNewlines)
            if priceTrimmed.isEmpty {
                priceCents = nil
            } else {
                guard let parsed = parsePriceCents(priceTrimmed) else {
                    throw BeanMetadataError.invalidArgument(strings("bean_v3_bad_price"))
                }
                priceCents = parsed > 0 ? parsed : nil
            }

            if !roastedOnOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               BeanCalendarDay.parseISO(roastedOnOverride.trimmingCharacters(in: .whitespacesAndNewlines)) == nil {
                throw BeanMetadataError.invalidArgument(strings("beans_bad_date"))
            }
            if !openedOn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               BeanCalendarDay.parseISO(openedOn.trimmingCharacters(in: .whitespacesAndNewlines)) == nil {
                throw BeanMetadataError.invalidArgument(strings("beans_bad_date"))
            }
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let sanitizedLastGrind = InitialReferenceGrindFieldView.sanitize(lastGrind)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let captured = (
            displayName: displayName,
            roaster: roaster,
            country: country,
            region: region,
            farm: farm,
            altitude: altitude,
            process: process,
            variety: variety,
            roastLevel: roastLevel,
            agtron: agtron,
            restDays: restDays,
            peakDays: peakDays,
            brewStyle: brewStyle,
            defaultDoseMg: defaultDoseMg,
            lastGrind: sanitizedLastGrind,
            flavorNotes: flavorNotes,
            rating: rating,
            brewNotes: brewNotes,
            pinned: pinned,
            lotCode: lotCode,
            roastedOnOverride: roastedOnOverride.trimmingCharacters(in: .whitespacesAndNewlines),
            roastedOnCleared: roastedOnCleared,
            openedOn: openedOn.trimmingCharacters(in: .whitespacesAndNewlines),
            openedOnCleared: openedOnCleared,
            priceCents: priceCents,
            currency: priceCents == nil ? "" : currency,
            storageStatus: storageStatus,
            archived: archived,
            remark: remark
        )

        let existingBeanMeta = store.beanMetadataSnapshot.beans[balance.batch.bean.id] ?? BeanMetadata()
        let existingBatchMeta = store.beanMetadataSnapshot.batches[balance.batch.id] ?? BatchMetadata()

        let capturedDefaultCurveId = proposedDefaultCurveId
        var candidateBean = existingBeanMeta
        candidateBean.displayName = captured.displayName
        candidateBean.roaster = captured.roaster
        candidateBean.country = captured.country
        candidateBean.region = captured.region
        candidateBean.farm = captured.farm
        candidateBean.altitude = captured.altitude
        candidateBean.process = captured.process
        candidateBean.variety = captured.variety
        candidateBean.roastLevel = captured.roastLevel
        candidateBean.agtron = captured.agtron
        candidateBean.restDays = captured.restDays
        candidateBean.peakDays = captured.peakDays
        candidateBean.brewStyle = captured.brewStyle
        candidateBean.defaultDoseMg = captured.defaultDoseMg
        candidateBean.lastGrind = captured.lastGrind
        candidateBean.flavorNotes = captured.flavorNotes
        candidateBean.rating = captured.rating
        candidateBean.brewNotes = captured.brewNotes
        candidateBean.pinned = captured.pinned
        if let capturedDefaultCurveId {
            candidateBean.defaultCurveId = capturedDefaultCurveId
        }

        var candidateBatch = existingBatchMeta
        candidateBatch.lotCode = captured.lotCode
        candidateBatch.roastedOnOverride = captured.roastedOnOverride
        candidateBatch.roastedOnCleared = captured.roastedOnCleared
        candidateBatch.openedOn = captured.openedOn
        candidateBatch.openedOnCleared = captured.openedOnCleared
        candidateBatch.priceCents = captured.priceCents
        candidateBatch.currency = captured.currency
        candidateBatch.storageStatus = captured.storageStatus
        candidateBatch.archived = captured.archived
        candidateBatch.remark = captured.remark

        // Pre-validate every Bean & Batch field length/bound before performing the first disk write.
        do {
            _ = try BeanMetadataStore.sanitizeBeanMetadata(candidateBean)
            _ = try BeanMetadataStore.sanitizeBatchMetadata(candidateBatch)
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let beanEditClosure: @Sendable (BeanMetadata) -> BeanMetadata = { cur in
            var next = cur
            next.displayName = captured.displayName
            next.roaster = captured.roaster
            next.country = captured.country
            next.region = captured.region
            next.farm = captured.farm
            next.altitude = captured.altitude
            next.process = captured.process
            next.variety = captured.variety
            next.roastLevel = captured.roastLevel
            next.agtron = captured.agtron
            next.restDays = captured.restDays
            next.peakDays = captured.peakDays
            next.brewStyle = captured.brewStyle
            next.defaultDoseMg = captured.defaultDoseMg
            next.lastGrind = captured.lastGrind
            next.flavorNotes = captured.flavorNotes
            next.rating = captured.rating
            next.brewNotes = captured.brewNotes
            next.pinned = captured.pinned
            if let capturedDefaultCurveId {
                next.defaultCurveId = capturedDefaultCurveId
            }
            return next
        }

        let batchEditClosure: @Sendable (BatchMetadata) -> BatchMetadata = { cur in
            var next = cur
            next.lotCode = captured.lotCode
            next.roastedOnOverride = captured.roastedOnOverride
            next.roastedOnCleared = captured.roastedOnCleared
            next.openedOn = captured.openedOn
            next.openedOnCleared = captured.openedOnCleared
            next.priceCents = captured.priceCents
            next.currency = captured.currency
            next.storageStatus = captured.storageStatus
            next.archived = captured.archived
            next.remark = captured.remark
            return next
        }

        isSaving = true
        defer { isSaving = false }
        var beanWriteSucceeded = false
        do {
            if let customCommitAction {
                try await customCommitAction(beanEditClosure, batchEditClosure)
            } else {
                try await store.updateBeanMetadata(beanId: balance.batch.bean.id, beanEditClosure)
                beanWriteSucceeded = true
                try await store.updateBatchMetadata(batchId: balance.batch.id, batchEditClosure)
            }
            onSaved()
            dismiss()
        } catch {
            if beanWriteSucceeded {
                errorMessage = strings.bi(
                    "豆款档案已保存，但批次信息保存失败（\(error.localizedDescription)）。请核对后重试保存。",
                    "Bean profile was saved, but batch details failed to save (\(error.localizedDescription)). Please retry."
                )
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Default Bean Dose Editor Sheet

struct DefaultBeanDoseEditorSheet: View {
    let store: AppShellStore
    let balance: BatchBalance
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var doseText: String = ""
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    private let quickPresetsGrams: [Double] = [15.0, 18.0, 19.0, 20.0]

    private var parsedDoseMg: Int64? {
        guard let mg = try? BeanQuantity.parseGrams(doseText),
              mg > 0,
              mg <= BeanMetadataStore.maxDoseMg else {
            return nil
        }
        return mg
    }

    private var liveCupPreview: BeanCupEstimate.Estimate? {
        guard let doseMg = parsedDoseMg else { return nil }
        return BeanCupEstimate.estimate(
            initialMg: balance.batch.initialMg,
            balanceMg: balance.balanceMg,
            dose: BeanCupEstimate.ResolvedDose(doseMg: doseMg, source: .defaultDose)
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        inlineErrorBanner(errorMessage)
                    }

                    HoyiGroupedSection(
                        title: balance.batch.bean.name,
                        footer: strings("default_bean_dose_dialog_hint")
                    ) {
                        HStack(spacing: 8) {
                            Button {
                                stepDose(byGrams: -0.5)
                            } label: {
                                Image(systemName: "minus")
                                    .font(.system(size: 15, weight: .semibold))
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiSubtle(shape: .circle))

                            HStack(spacing: 4) {
                                TextField("18", text: $doseText)
                                    .keyboardType(.decimalPad)
                                    .textFieldStyle(.plain)
                                    .hoyiNumericReadout(.section, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .multilineTextAlignment(.center)
                                    .frame(minHeight: 48)
                                    .accessibilityIdentifier("default_bean_dose_field")
                                Text("g")
                                    .hoyiTypography(.action, weightOverride: 500)
                                    .foregroundStyle(theme.muted)
                            }
                            .padding(.horizontal, 12)
                            .hoyiSurface(.inputField)

                            Button {
                                stepDose(byGrams: 0.5)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 15, weight: .semibold))
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiSubtle(shape: .circle))
                        }

                        HStack(spacing: 8) {
                            ForEach(quickPresetsGrams, id: \.self) { grams in
                                let label = grams.truncatingRemainder(dividingBy: 1) == 0
                                    ? "\(Int(grams)) g"
                                    : String(format: "%.1f g", grams)
                                Button {
                                    doseText = grams.truncatingRemainder(dividingBy: 1) == 0
                                        ? "\(Int(grams))"
                                        : String(format: "%.1f", grams)
                                    errorMessage = nil
                                } label: {
                                    Text(label)
                                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity)
                                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                }
                                .buttonStyle(.hoyiSubtle(shape: .capsule))
                            }
                        }

                        if let preview = liveCupPreview {
                            BeanCupEstimatePreviewRow(
                                estimate: preview,
                                mode: .editBatch,
                                identifier: "default_bean_dose_cups_preview"
                            )
                        }
                    }
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("default_bean_dose_dialog_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("beans_cancel")) { dismiss() }
                        .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings("default_bean_dose_save")) {
                        Task { await saveDefaultDose() }
                    }
                    .disabled(isSaving)
                    .frame(minWidth: 48, minHeight: 48)
                    .accessibilityIdentifier("default_bean_dose_save_button")
                }
            }
            .onAppear {
                if doseText.isEmpty {
                    let configured = store.defaultBeanConfig?.beanId == balance.batch.bean.id
                        ? store.defaultBeanConfig?.doseMg
                        : nil
                    let metaDefault = store.beanMetadataSnapshot.beans[balance.batch.bean.id]?.defaultDoseMg
                    let initial = DefaultBeanResolver.resolveDoseMg(configuredDoseMg: configured, lastDoseMg: metaDefault)
                    doseText = BeanQuantity.formatGrams(initial)
                }
            }
        }
    }

    private func stepDose(byGrams delta: Double) {
        let currentMg = (try? BeanQuantity.parseGrams(doseText)) ?? DefaultBeanResolver.fallbackDoseMg
        let deltaMg = Int64((delta * 1_000.0).rounded())
        let nextMg = min(max(1_000, currentMg + deltaMg), BeanMetadataStore.maxDoseMg)
        doseText = BeanQuantity.formatGrams(nextMg)
        errorMessage = nil
    }

    private func saveDefaultDose() async {
        guard let doseMg = parsedDoseMg else {
            errorMessage = strings("default_bean_dose_invalid")
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let updated = try await store.updateDefaultBeanDose(beanId: balance.batch.bean.id, doseMg: doseMg)
            if !updated {
                try await store.setDefaultBean(
                    beanId: balance.batch.bean.id,
                    preferredBatchId: balance.batch.id,
                    doseMg: doseMg
                )
            }
            onSaved()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Prepare Bean Dose Sheet (with Default Bean Status Hints)

struct PrepareBeanDoseSheet: View {
    let store: AppShellStore
    let balance: BatchBalance
    let onPrepared: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var doseText: String = ""
    @State private var alsoSetDefault: Bool = false
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    private var isCurrentDefaultBean: Bool {
        store.defaultBeanConfig?.beanId == balance.batch.bean.id
    }

    private var otherDefaultBeanName: String? {
        guard let cfg = store.defaultBeanConfig, cfg.beanId != balance.batch.bean.id else { return nil }
        if let custom = store.beanMetadataSnapshot.beans[cfg.beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return store.beanBalances.first(where: { $0.batch.bean.id == cfg.beanId })?.batch.bean.name
    }

    private var isDisabledBatch: Bool {
        let meta = store.beanMetadataSnapshot.batches[balance.batch.id]
        let status = BeanMetadataStore.effectiveStorageStatus(meta)
        return meta?.archived == true
            || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
            || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
    }

    private var parsedDoseMg: Int64? {
        guard let mg = try? BeanQuantity.parseGrams(doseText), mg > 0 else { return nil }
        return mg
    }

    private var defaultStatusHintText: String? {
        if isCurrentDefaultBean {
            switch store.effectiveBeanState {
            case .skippedForNextShot:
                return strings("home_dose_default_skipped")
            case .defaultInsufficient, .defaultDepleted, .defaultArchived, .defaultMissing:
                return strings("home_dose_default_unavailable")
            default:
                return strings("home_dose_default_ready")
            }
        }
        if let other = otherDefaultBeanName {
            return strings.format("dose_set_default_replace_hint", other)
        }
        return nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        inlineErrorBanner(errorMessage)
                    }

                    HoyiGroupedSection(
                        title: balance.batch.bean.name,
                        footer: strings("dose_subtitle")
                    ) {
                        labeledTextField(
                            label: strings.bi("本杯投粉量（g）", "Dose for this cup (g)"),
                            placeholder: "18",
                            text: $doseText,
                            keyboard: .decimalPad,
                            identifier: "prepare_sheet_dose_field"
                        )

                        if let doseMg = parsedDoseMg {
                            let projected = balance.balanceMg - doseMg
                            Text(strings.format(
                                "dose_balance_preview",
                                BeanQuantity.formatGrams(balance.balanceMg),
                                BeanQuantity.formatGrams(max(0, projected))
                            ))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(projected >= 0 ? theme.muted : theme.alarm)
                            .monospacedDigit()
                        }

                        HoyiHairlineDivider()

                        if isCurrentDefaultBean {
                            HStack(spacing: 8) {
                                Text(strings("default_bean_badge"))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                    .foregroundStyle(theme.onPrimary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule(style: .continuous).fill(theme.primary))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(strings("dose_set_default_already"))
                                        .hoyiTypography(.auxiliary, weightOverride: 550)
                                        .foregroundStyle(theme.ink)
                                    if let hint = defaultStatusHintText {
                                        Text(hint)
                                            .hoyiTypography(.caption)
                                            .foregroundStyle(theme.muted)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(10)
                            .hoyiSurface(.innerCell)
                            .accessibilityIdentifier("prepare_sheet_default_status_hint")
                        } else if !isDisabledBatch {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(strings("dose_set_default_checkbox"))
                                        .hoyiTypography(.auxiliary, weightOverride: 550)
                                        .foregroundStyle(theme.ink)
                                    if let hint = defaultStatusHintText {
                                        Text(hint)
                                            .hoyiTypography(.caption)
                                            .foregroundStyle(theme.muted)
                                    }
                                }
                                Spacer(minLength: 8)
                                Toggle(strings("dose_set_default_checkbox"), isOn: $alsoSetDefault)
                                    .labelsHidden()
                                    .toggleStyle(StudioMonochromeToggleStyle())
                                    .accessibilityIdentifier("prepare_sheet_set_default_toggle")
                            }
                            .frame(minHeight: 48)
                        }
                    }
                }
                .padding(16)
                .hoyiReadableContentWidth(enabled: true)
            }
            .background(theme.page)
            .navigationTitle(strings("dose_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("beans_cancel")) { dismiss() }
                        .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(strings.bi("备豆", "Prepare")) {
                        Task { await commitPreparation() }
                    }
                    .disabled(isSaving)
                    .frame(minWidth: 48, minHeight: 48)
                    .accessibilityIdentifier("prepare_sheet_confirm_button")
                }
            }
            .onAppear {
                if doseText.isEmpty {
                    let metaDefault = store.beanMetadataSnapshot.beans[balance.batch.bean.id]?.defaultDoseMg
                    let defaultCfg = isCurrentDefaultBean ? store.defaultBeanConfig?.doseMg : nil
                    let resolved = DefaultBeanResolver.resolveDoseMg(configuredDoseMg: defaultCfg, lastDoseMg: metaDefault)
                    let clamped = balance.balanceMg > 0 ? min(resolved, balance.balanceMg) : resolved
                    doseText = BeanQuantity.formatGrams(clamped)
                }
            }
        }
    }

    private func commitPreparation() async {
        guard let doseMg = parsedDoseMg else {
            errorMessage = strings("beans_bad_quantity")
            return
        }
        guard doseMg <= balance.balanceMg else {
            errorMessage = strings("dose_insufficient_stock")
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await store.prepareBeanDose(batchId: balance.batch.id, doseMg: doseMg)
            if alsoSetDefault && !isCurrentDefaultBean && !isDisabledBatch {
                try await store.setDefaultBean(
                    beanId: balance.batch.bean.id,
                    preferredBatchId: balance.batch.id,
                    doseMg: doseMg
                )
            }
            onPrepared()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Shared Cup Estimate Preview Row

private struct BeanCupEstimatePreviewRow: View {
    enum Mode {
        case entry
        case editBatch
    }

    let estimate: BeanCupEstimate.Estimate
    let mode: Mode
    let identifier: String

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var warmGold: Color { theme.tokens.warmGold.color }

    private var previewText: String {
        let doseText = BeanQuantity.formatGrams(estimate.doseMg)
        switch mode {
        case .entry:
            if estimate.isLessThanOneCup {
                return strings.format("bean_entry_cups_preview_less_than_one", doseText)
            }
            if estimate.totalCups == 1 {
                return strings.format("bean_entry_cups_preview_one", 1, doseText)
            }
            return strings.format("bean_entry_cups_preview", estimate.totalCups, doseText)
        case .editBatch:
            let remainingText = estimate.remainingCupsDisplay
            if estimate.totalCups == 1 {
                return strings.format("bean_entry_cups_preview_remaining_one", remainingText, 1, doseText)
            }
            return strings.format("bean_entry_cups_preview_remaining", remainingText, estimate.totalCups, doseText)
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(estimate.isLessThanOneCup ? warmGold : theme.muted)
            Text(previewText)
                .hoyiTypography(.caption, weightOverride: 550)
                .foregroundStyle(estimate.isLessThanOneCup ? warmGold : theme.ink)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell)
        .accessibilityIdentifier(identifier)
    }
}

// MARK: - Shared Sheet Helpers

private extension View {
    func inlineErrorBanner(_ message: String) -> some View {
        SheetInlineErrorBanner(message: message)
    }

    func labeledTextField(
        label: String,
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType = .default,
        identifier: String? = nil
    ) -> some View {
        LabeledSheetField(
            label: label,
            placeholder: placeholder,
            text: text,
            keyboard: keyboard,
            identifier: identifier
        )
    }
}

private struct SheetInlineErrorBanner: View {
    let message: String

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.alarm)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
    }
}

private struct LabeledSheetField: View {
    let label: String
    let placeholder: String
    @Binding var text: String
    let keyboard: UIKeyboardType
    let identifier: String?

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
            TextField(placeholder, text: $text)
                .keyboardType(keyboard)
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField)
                .accessibilityIdentifier(identifier ?? "")
        }
    }
}

/// Shared single-line (max 80 chars) input for「起始参考研磨度 / Initial reference grind」
/// used in both Add Bean and Edit Bean sheets (PR #385).
struct InitialReferenceGrindFieldView: View {
    @Binding var text: String
    let language: AppLanguage
    var identifier: String? = nil

    @Environment(\.hoyiTheme) private var theme

    static func sanitize(_ raw: String) -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        if singleLine.count <= BeanMetadataStore.maxGrindChars {
            return singleLine
        }
        return String(singleLine.prefix(BeanMetadataStore.maxGrindChars))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(HoyiV010Strings.string("bean_initial_reference_grind_label", language: language))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer(minLength: 4)
                if !text.isEmpty {
                    Text(verbatim: "\(text.count)/\(BeanMetadataStore.maxGrindChars)")
                        .hoyiTypography(.navBottomLabel, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }

            TextField(
                HoyiV010Strings.string("bean_initial_reference_grind_placeholder", language: language),
                text: $text,
                axis: .horizontal
            )
            .textFieldStyle(.plain)
            .hoyiTypography(.body)
            .foregroundStyle(theme.ink)
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .hoyiSurface(.inputField)
            .accessibilityIdentifier(identifier ?? "beans_initial_reference_grind_field")
            .onChange(of: text) { _, newValue in
                let sanitized = Self.sanitize(newValue)
                if sanitized != newValue {
                    text = sanitized
                }
            }

            Text(HoyiV010Strings.string("bean_initial_reference_grind_hint", language: language))
                .hoyiTypography(.caption, weightOverride: 400)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
