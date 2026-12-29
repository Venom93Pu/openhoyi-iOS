import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UTF-8 (no BOM) LF-terminated 6-column CSV `FileDocument` for shot sample exports.
struct ShotCsvFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText]

    var content: String

    init(content: String) {
        self.content = content
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.content = text
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(content.utf8))
    }
}

/// Porcelain/Obsidian 1080px live poster preview, tasting note copy, PNG share,
/// and 6-column raw sample CSV exporter (`openhoyi-shot-YYYY-MM-DD.csv`).
struct ShotShareWorkbenchView: View {
    let store: AppShellStore
    let entry: ShotHistoryEntry
    let initialSamples: [ShotPoint]
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var samples: [ShotPoint]
    @State private var options: ShotShareOptions
    @State private var shopSignature: String
    @State private var lastSavedShopSignature: String
    @State private var didEditShopSignature: Bool = false
    @State private var renderedImage: UIImage?
    @State private var renderedPngURL: URL?
    @State private var renderGeneration: Int = 0
    @State private var csvDocument: ShotCsvFileDocument?
    @State private var showingCsvExporter: Bool = false
    @State private var showingFullPreview: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false

    init(
        store: AppShellStore,
        entry: ShotHistoryEntry,
        initialSamples: [ShotPoint],
        onDismiss: (() -> Void)? = nil
    ) {
        self.store = store
        self.entry = entry
        self.initialSamples = initialSamples
        self.onDismiss = onDismiss
        _samples = State(initialValue: initialSamples)
        _options = State(initialValue: store.shotShareOptions)
        let defaultSig = store.todayMenuSnapshot.sharedShopSignature
            ?? store.todayMenuSnapshot.customBarSignature
            ?? ""
        let initialSig = String(defaultSig.prefix(ShotShareRenderInput.maxShopSignatureLength))
        _shopSignature = State(initialValue: initialSig)
        _lastSavedShopSignature = State(initialValue: initialSig)
    }

    private var isPhotoWallpaper: Bool {
        if case .photo = store.pageBackgroundConfig.choice {
            return true
        }
        return false
    }

    private var cardBackground: Color {
        isPhotoWallpaper ? theme.surface.opacity(0.96) : theme.surface
    }

    private var elevatedBackground: Color {
        isPhotoWallpaper ? theme.page.opacity(0.95) : theme.page
    }

    private var journalEntry: BrewJournalEntry? {
        store.brewJournalEntries[entry.id]
    }

    private var curveItem: CurveLibraryItem? {
        store.allCurveLibraryItems.first(where: { $0.id == entry.curveId })
    }

    private var curveName: String {
        store.factoryCurveCatalog?.curve(id: entry.curveId)?.name
            ?? curveItem?.name
            ?? entry.curveId
    }

    private var dateSlug: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))
    }

    private var csvBaseFilename: String {
        "openhoyi-shot-\(dateSlug)"
    }

    private var dateDisplayText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))
    }

    private var renderKey: String {
        "\(entry.id)|\(samples.count)|\(options.theme.rawValue)|\(options.showBeanFlavor)|\(options.showNotes)|\(options.showSignature)|\(options.includeRecipeQr)|\(options.showPressure)|\(options.showWaterFlow)|\(options.showScaleFlow)|\(options.showTemperature)|\(shopSignature)|\(store.language.rawValue)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let feedbackMessage {
                        feedbackBanner(message: feedbackMessage, isError: feedbackIsError)
                    }

                    previewCard
                    actionsCard
                    styleAndContentCard
                    curvesToggleCard
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.bottom, 28)
            }
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .navigationTitle(strings("shot_share_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) {
                        if let onDismiss {
                            onDismiss()
                        } else {
                            dismiss()
                        }
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .task(id: entry.id) {
                if samples.isEmpty {
                    samples = await store.loadShotSamples(shotId: entry.id)
                }
            }
            .task(id: renderKey) {
                if renderedImage != nil {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { return }
                }
                if didEditShopSignature && shopSignature != lastSavedShopSignature {
                    let signatureToPersist = shopSignature
                    let saved = await store.updateShotPrintShopSignature(signatureToPersist)
                    guard !Task.isCancelled else { return }
                    if saved {
                        lastSavedShopSignature = signatureToPersist
                        didEditShopSignature = false
                    }
                }
                renderPosterOffscreen()
            }
            .onDisappear {
                if didEditShopSignature && shopSignature != lastSavedShopSignature {
                    let pendingSignature = shopSignature
                    let targetStore = store
                    Task { @MainActor in
                        await targetStore.updateShotPrintShopSignature(pendingSignature)
                    }
                }
            }
            .sheet(isPresented: $showingFullPreview) {
                fullPreviewSheet
            }
            .fileExporter(
                isPresented: $showingCsvExporter,
                document: csvDocument,
                contentType: .commaSeparatedText,
                defaultFilename: csvBaseFilename
            ) { result in
                switch result {
                case .success:
                    feedbackMessage = "\(strings("shot_share_csv_saved")) · \(csvBaseFilename).csv"
                    feedbackIsError = false
                case .failure(let error):
                    feedbackMessage = error.localizedDescription
                    feedbackIsError = true
                }
            }
        }
    }

    // MARK: - Live Poster Preview

    private var previewCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(strings("share_workbench_preview_label"))
                    .hoyiTypography(.navBottomLabel, weightOverride: 700)
                    .foregroundStyle(theme.muted)
                Spacer()
                if samples.isEmpty {
                    Text(strings("shot_share_no_samples_card"))
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.preheatAmber)
                }
            }

            Button {
                if renderedImage != nil {
                    showingFullPreview = true
                }
            } label: {
                Group {
                    if let renderedImage {
                        Image(uiImage: renderedImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 320)
                            .clipShape(RoundedRectangle(cornerRadius: theme.controlRadius))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(strings("share_workbench_full_preview_title"))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    // MARK: - Primary Actions (Copy Note / Share PNG / Export CSV)

    private var actionsCard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    copyNoteText()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                        Text(strings("shot_share_action_copy_note"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shot_share_copy_note_button")

                if let pngURL = renderedPngURL {
                    ShareLink(
                        item: pngURL,
                        preview: SharePreview(curveName, image: Image(uiImage: renderedImage ?? UIImage()))
                    ) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text(strings("shot_share_action_card"))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                    }
                }
            }

            VStack(spacing: 4) {
                Button {
                    triggerCsvExport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "tablecells")
                        Text(strings("shot_share_more_csv"))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .hoyiTypography(.action, weightOverride: 500)
                    .foregroundStyle(samples.isEmpty ? theme.onDisabled : theme.ink)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(samples.isEmpty ? theme.disabled : elevatedBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("shot_share_csv_button")

                Text("\(csvBaseFilename).csv")
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    // MARK: - Style, Signature & Toggle Cards

    private var styleAndContentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(strings("share_workbench_section_style"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                .foregroundStyle(theme.muted)

            Picker(strings("share_workbench_section_style"), selection: Binding(
                get: { options.theme },
                set: { newTheme in
                    var updated = options
                    updated.theme = newTheme
                    persistOptions(updated)
                }
            )) {
                Text(strings("share_workbench_style_porcelain")).tag(ShareCardTheme.porcelain)
                Text(strings("share_workbench_style_obsidian")).tag(ShareCardTheme.obsidian)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 48)
            .accessibilityIdentifier("shot_share_theme_picker")

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(strings("shot_share_signature_label"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    Text("\(shopSignature.count)/\(ShotShareRenderInput.maxShopSignatureLength)")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                TextField(strings("shot_share_signature_empty"), text: $shopSignature)
                    .textFieldStyle(.plain)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    .onChange(of: shopSignature) { _, newValue in
                        if newValue.count > ShotShareRenderInput.maxShopSignatureLength {
                            shopSignature = String(newValue.prefix(ShotShareRenderInput.maxShopSignatureLength))
                        }
                        didEditShopSignature = true
                    }
            }

            Text(strings("share_workbench_section_content"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                .foregroundStyle(theme.muted)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                optionChip(title: strings("shot_share_chip_flavor"), isOn: options.showBeanFlavor) {
                    var next = options; next.showBeanFlavor.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_chip_review"), isOn: options.showNotes) {
                    var next = options; next.showNotes.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_chip_signature"), isOn: options.showSignature) {
                    var next = options; next.showSignature.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_chip_recipe_qr"), isOn: options.includeRecipeQr) {
                    var next = options; next.includeRecipeQr.toggle(); persistOptions(next)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    private var curvesToggleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings("share_workbench_section_curves"))
                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                .foregroundStyle(theme.muted)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], spacing: 8) {
                optionChip(title: strings("shot_share_curve_pressure"), isOn: options.showPressure) {
                    var next = options; next.showPressure.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_curve_water"), isOn: options.showWaterFlow) {
                    var next = options; next.showWaterFlow.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_curve_flow"), isOn: options.showScaleFlow) {
                    var next = options; next.showScaleFlow.toggle(); persistOptions(next)
                }
                optionChip(title: strings("shot_share_curve_temp"), isOn: options.showTemperature) {
                    var next = options; next.showTemperature.toggle(); persistOptions(next)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    private func optionChip(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .hoyiTypography(.navBottomLabel, weightOverride: isOn ? 700 : 500)
            .foregroundStyle(isOn ? theme.onPrimary : theme.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(isOn ? theme.primary : elevatedBackground))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(isOn ? theme.primary : theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func feedbackBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? theme.alarm : theme.success)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(isError ? theme.warningSurface : cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(isError ? theme.warningBorder : theme.border, lineWidth: 1))
    }

    private var fullPreviewSheet: some View {
        NavigationStack {
            ScrollView {
                if let renderedImage {
                    Image(uiImage: renderedImage)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                }
            }
            .background(theme.page)
            .navigationTitle(strings("share_workbench_full_preview_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) { showingFullPreview = false }
                        .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
    }

    // MARK: - Actions & Model Building

    private func persistOptions(_ updated: ShotShareOptions) {
        options = updated
        Task { await store.updateShotShareOptions(updated) }
    }

    private func copyNoteText() {
        let model = buildNoteModel()
        let text = ShotShareTextFormatter.formatShotNoteText(model: model, options: options)
        UIPasteboard.general.string = text
        feedbackMessage = strings("shot_share_note_copied")
        feedbackIsError = false
    }

    private func triggerCsvExport() {
        guard !samples.isEmpty else {
            feedbackMessage = strings("shot_share_csv_empty")
            feedbackIsError = true
            return
        }
        let csv = ShotCsvExporter.formatCSV(samples)
        csvDocument = ShotCsvFileDocument(content: csv)
        showingCsvExporter = true
    }

    private func renderPosterOffscreen() {
        let input = buildRenderInput()
        let image = PosterCardRenderer.renderShotShare(input: input, options: options)
        renderedImage = image
        let previousURL = renderedPngURL
        if let png = PosterCardRenderer.pngData(for: image) {
            renderGeneration &+= 1
            let safeShotPrefix = String(entry.id.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(8))
            let shotToken = safeShotPrefix.isEmpty ? "shot" : safeShotPrefix
            let nonce = String(UUID().uuidString.prefix(6)).lowercased()
            let fileName = "openhoyi-shot-poster-\(dateSlug)-\(shotToken)-\(options.theme.rawValue)-\(renderGeneration)-\(nonce).png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            do {
                try png.write(to: url, options: .atomic)
                renderedPngURL = url
                if let previousURL, previousURL != url {
                    try? FileManager.default.removeItem(at: previousURL)
                }
            } catch {
                renderedPngURL = nil
            }
        } else {
            renderedPngURL = nil
        }
    }

    private func buildRenderInput() -> ShotShareRenderInput {
        let summary = ComparisonDifferences.summarize(status: entry.status, points: samples)
        let notes = journalEntry?.notes
        let beanMeta = notes?.beanId.flatMap { store.beanMetadataSnapshot.beans[$0] }
        let doseText = notes?.doseMg.map { "\(BeanQuantity.formatGrams($0)) g" }
        let yieldText = entry.weightHundredthsGram.map { String(format: "%.1f g", Double($0) / 100.0) }
        let ratioText: String? = {
            guard let doseMg = notes?.doseMg, doseMg > 0, let weightH = entry.weightHundredthsGram, weightH > 0 else {
                return nil
            }
            let ratio = (Double(weightH) / 100.0) / (Double(doseMg) / 1_000.0)
            return String(format: "1:%.1f", ratio)
        }()
        let durationText = entry.elapsedMs.map { String(format: "%.1f s", Double($0) / 1_000.0) }
        let peakPressureText: String? = {
            guard case .value(let tenths) = summary[.pressure] else { return nil }
            return String(format: "%.1f bar", Double(tenths) / 10.0)
        }()
        let waterText: String? = {
            guard case .value(let tenths) = summary[.water] else { return nil }
            return String(format: "%.1f ml", Double(tenths) / 10.0)
        }()
        let temperatureText: String? = {
            guard case .value(let tenths) = summary[.temperature] else { return nil }
            return String(format: "%.1f °C", Double(tenths) / 10.0)
        }()

        let qrPayload: String? = {
            if let doc = curveItem?.customDocument {
                return try? CurveShareCodec.encodeShareUrl(doc)
            }
            if let seq = curveItem?.sequenceDocument {
                return try? CurveShareCodec.encodeShareUrl(seq)
            }
            return nil
        }()

        return ShotShareRenderInput(
            curveName: curveName,
            dateText: dateDisplayText,
            status: entry.status == .ended ? "ENDED_OBSERVED" : entry.status.rawValue,
            doseText: doseText,
            yieldText: yieldText,
            ratioText: ratioText,
            durationText: durationText,
            peakPressureText: peakPressureText,
            waterText: waterText,
            temperatureText: temperatureText,
            samples: samples,
            beanName: notes?.beanName,
            roaster: beanMeta?.roaster.isEmpty == false ? beanMeta?.roaster : nil,
            flavorNotes: beanMeta?.flavorNotes.isEmpty == false ? beanMeta?.flavorNotes : nil,
            tastingNote: notes?.taste.isEmpty == false ? notes?.taste : nil,
            grindSetting: notes?.grind.isEmpty == false ? notes?.grind : nil,
            rating: notes?.rating,
            shopSignature: shopSignature.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : shopSignature,
            qrPayload: qrPayload,
            language: store.language
        )
    }

    private func buildNoteModel() -> ShotNoteShareModel {
        let input = buildRenderInput()
        return ShotNoteShareModel(
            curveTitle: input.curveName,
            beanName: input.beanName,
            temperatureSummary: input.temperatureText,
            shopSignature: input.shopSignature,
            doseGrams: input.doseText,
            yieldGrams: input.yieldText,
            ratioText: input.ratioText,
            durationSeconds: input.durationText,
            grindSetting: input.grindSetting,
            beanFlavor: input.flavorNotes,
            tastingNote: input.tastingNote
        )
    }
}
