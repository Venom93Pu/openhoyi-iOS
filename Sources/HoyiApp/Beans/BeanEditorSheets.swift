import HoyiData
import HoyiPresentation
import SwiftUI

// MARK: - Add Bean Batch Sheet

struct AddBeanBatchSheet: View {
    let store: AppShellStore
    let onSaved: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var useExistingBean: Bool = false
    @State private var selectedExistingBeanId: String = ""
    @State private var beanName: String = ""
    @State private var weightGrams: String = "250"
    @State private var customBatchId: String = ""
    @State private var roastedDateISO: String = ""
    @State private var purchasedDateISO: String = ""
    @State private var openedDateISO: String = ""
    @State private var errorMessage: String?
    @State private var isSaving: Bool = false

    private var existingBeans: [Bean] {
        var seen = Set<String>()
        return store.beanBalances.compactMap { balance in
            let bean = balance.batch.bean
            guard seen.insert(bean.id).inserted else { return nil }
            return bean
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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

        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await store.addBeanBatch(batch: batch)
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

        let taggedReason = "[\(mode.rawValue)] \(cleanedReason)"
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
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var selectedSection: Int = 0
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
                HStack(spacing: 10) {
                    labeledTextField(label: strings("bean_v3_default_dose"), placeholder: "18", text: $defaultDoseText, keyboard: .decimalPad)
                    labeledTextField(label: strings("bean_v3_last_grind"), placeholder: "3.2", text: $lastGrind)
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

    private func loadInitialValues() {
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
            lastGrind: lastGrind,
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

        isSaving = true
        defer { isSaving = false }
        var beanWriteSucceeded = false
        do {
            try await store.updateBeanMetadata(beanId: balance.batch.bean.id) { cur in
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
                return next
            }
            beanWriteSucceeded = true
            try await store.updateBatchMetadata(batchId: balance.batch.id) { cur in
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
