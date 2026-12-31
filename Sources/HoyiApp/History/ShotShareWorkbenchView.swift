import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// UTF-8 (no BOM) LF-terminated raw shot CSV `FileDocument` (6 columns standard,
/// conditional 7th column `lever_opening_pct` for left-lever shots; strictly unsmoothed).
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

/// Porcelain/Obsidian 1080px live poster preview (with Settings-toggleable `#378` static zero-phase
/// curve smoothing), tasting note copy, PNG share, and 100% raw unsmoothed CSV exporter
/// (`openhoyi-shot-YYYY-MM-DD.csv`, conditional 7th column `lever_opening_pct`). Zero thermal receipt
/// or Direction 4 printer placeholders.
struct ShotShareWorkbenchView: View {
    let store: AppShellStore
    let entry: ShotHistoryEntry
    let initialSamples: [ShotPoint]
    let aiReportText: String?
    let associatedReports: [AiAssociatedReportItem]?
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var samples: [ShotPoint]
    @State private var options: ShotShareOptions
    @State private var selectedAiReportId: String?
    @State private var shopSignature: String
    @State private var lastSavedShopSignature: String
    @State private var didEditShopSignature: Bool = false
    @State private var renderedImage: UIImage?
    @State private var renderedPngURL: URL?
    @State private var renderGeneration: Int = 0
    @State private var csvDocument: ShotCsvFileDocument?
    @State private var showingCsvExporter: Bool = false
    @State private var showingVisualizerSheet: Bool = false
    @State private var showingFullPreview: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var copyHapticTrigger: Int = 0

    init(
        store: AppShellStore,
        entry: ShotHistoryEntry,
        initialSamples: [ShotPoint],
        aiReportText: String? = nil,
        associatedReports: [AiAssociatedReportItem]? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.store = store
        self.entry = entry
        self.initialSamples = initialSamples
        self.aiReportText = aiReportText
        self.associatedReports = associatedReports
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
        store.pageBackgroundConfig.isPhoto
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

    private var availableAiReports: [AiAssociatedReportItem] {
        var items = associatedReports ?? store.associatedAiReports(forShotId: entry.id)
        if let rawText = aiReportText?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawText.isEmpty,
           !items.contains(where: { $0.markdownBody.trimmingCharacters(in: .whitespacesAndNewlines) == rawText }) {
            let fallbackTitle = store.language == .chinese ? "AI 分析报告" : "AI Analysis Report"
            let injected = AiAssociatedReportItem(
                id: "injected-ai-report-\(entry.id)",
                shotId: entry.id,
                title: AiReportMarkdownParser.suggestReportTitle(from: rawText, fallback: fallbackTitle),
                markdownBody: rawText,
                modelLabel: store.resolvedActiveAiModelLabel(),
                createdAtMs: entry.startedAtMs,
                source: .analysisReport
            )
            items.insert(injected, at: 0)
        }
        return items
    }

    private var selectedAiReport: AiAssociatedReportItem? {
        let items = availableAiReports
        guard !items.isEmpty else { return nil }
        if let id = selectedAiReportId, let match = items.first(where: { $0.id == id }) {
            return match
        }
        return items.first
    }

    private var renderKey: String {
        "\(entry.id)|\(samples.count)|\(store.chartAdaptiveSmoothingEnabled)|\(options.theme.rawValue)|\(options.showBeanFlavor)|\(options.showNotes)|\(options.showSignature)|\(options.includeRecipeQr)|\(options.includeAiReport)|\(selectedAiReport?.id ?? "none")|\(options.showPressure)|\(options.showWaterFlow)|\(options.showScaleFlow)|\(options.showTemperature)|\(shopSignature)|\(store.language.rawValue)"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let feedbackMessage {
                        feedbackBanner(message: feedbackMessage, isError: feedbackIsError)
                    }

                    previewCard.hoyiTypeBoundary()
                    actionsCard.hoyiTypeBoundary()
                    styleAndContentCard.hoyiTypeBoundary()
                    curvesToggleCard.hoyiTypeBoundary()
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.bottom, 28)
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .hoyiHaptic(.success, trigger: copyHapticTrigger)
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
                await renderPosterOffscreenAsync()
            }
            .onDisappear {
                if let url = renderedPngURL {
                    try? FileManager.default.removeItem(at: url)
                }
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
            .sheet(isPresented: $showingVisualizerSheet) {
                VisualizerUploadSheet(
                    store: store,
                    entry: entry,
                    samples: samples
                )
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
        HoyiGroupedSection(
            title: strings("share_workbench_preview_label"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            if samples.isEmpty {
                HoyiInlineFooterNote(text: strings("shot_share_no_samples_card"), warning: true)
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
                            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                            )
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
            }
            .buttonStyle(.hoyiChrome(scaleOnPress: false))
            .accessibilityLabel(strings("share_workbench_full_preview_title"))
        }
    }

    // MARK: - Primary Actions (Copy Note / Share PNG / Export CSV)

    private var actionsCard: some View {
        HoyiGroupedSection(photoWallpaper: isPhotoWallpaper, contentPadding: 12, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    copyNoteText()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings("shot_share_action_copy_note"))
                            .hoyiTypography(.action, weightOverride: 550)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.primaryActionRadius)))
                .accessibilityIdentifier("shot_share_copy_note_button")

                if let pngURL = renderedPngURL {
                    ShareLink(
                        item: pngURL,
                        preview: SharePreview(curveName, image: Image(uiImage: renderedImage ?? UIImage()))
                    ) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .medium))
                            Text(strings("shot_share_action_card"))
                                .hoyiTypography(.action, weightOverride: 700)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(theme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                        .background(
                            RoundedRectangle(cornerRadius: theme.primaryActionRadius, style: .continuous)
                                .fill(theme.primary)
                        )
                    }
                }
            }

            VStack(spacing: 4) {
                Button {
                    triggerCsvExport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "tablecells")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings("shot_share_more_csv"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(samples.isEmpty)
                .accessibilityIdentifier("shot_share_csv_button")

                Text("\(csvBaseFilename).csv")
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Button {
                showingVisualizerSheet = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.up")
                        .font(.system(size: 14, weight: .medium))
                    Text(strings.bi("Visualizer.coffee / Shot JSON", "Visualizer.coffee / Shot JSON"))
                        .hoyiTypography(.action, weightOverride: 550)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .padding(.horizontal, 16)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .disabled(samples.isEmpty)
            .accessibilityIdentifier("shot_share_visualizer_button")
        }
    }

    // MARK: - Style, Signature & Toggle Cards

    private var styleAndContentCard: some View {
        HoyiGroupedSection(
            title: strings("share_workbench_section_style"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 12
        ) {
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
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    Text(verbatim: "\(shopSignature.count)/\(ShotShareRenderInput.maxShopSignatureLength)")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                TextField(strings("shot_share_signature_empty"), text: $shopSignature)
                    .textFieldStyle(.plain)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                    .onChange(of: shopSignature) { _, newValue in
                        if newValue.count > ShotShareRenderInput.maxShopSignatureLength {
                            shopSignature = String(newValue.prefix(ShotShareRenderInput.maxShopSignatureLength))
                        }
                        didEditShopSignature = true
                    }
            }

            HoyiHairlineDivider()

            Text(strings("share_workbench_section_content"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    optionChip(title: strings("shot_share_chip_flavor"), isOn: options.showBeanFlavor) {
                        var next = options; next.showBeanFlavor.toggle(); persistOptions(next)
                    }
                    optionChip(title: strings("shot_share_chip_review"), isOn: options.showNotes) {
                        var next = options; next.showNotes.toggle(); persistOptions(next)
                    }
                }
                HStack(spacing: 8) {
                    optionChip(title: strings("shot_share_chip_signature"), isOn: options.showSignature) {
                        var next = options; next.showSignature.toggle(); persistOptions(next)
                    }
                    optionChip(title: strings("shot_share_chip_recipe_qr"), isOn: options.includeRecipeQr) {
                        var next = options; next.includeRecipeQr.toggle(); persistOptions(next)
                    }
                }

                if !availableAiReports.isEmpty {
                    optionChip(
                        title: strings.bi("附带 AI 分析报告", "Include AI Report"),
                        isOn: options.includeAiReport,
                        accessibilityId: "shot_share_include_ai_report_toggle"
                    ) {
                        var next = options; next.includeAiReport.toggle(); persistOptions(next)
                    }

                    if options.includeAiReport {
                        if availableAiReports.count > 1 {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(strings.bi("选择要拼接到长图底部的报告", "Select AI Report to Append"))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .foregroundStyle(theme.muted)

                                ForEach(availableAiReports) { item in
                                    let isSelected = selectedAiReport?.id == item.id
                                    Button {
                                        selectedAiReportId = item.id
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundStyle(isSelected ? theme.primary : theme.muted)
                                            Text(item.title)
                                                .hoyiTypography(.caption, weightOverride: isSelected ? 700 : 500)
                                                .foregroundStyle(theme.ink)
                                                .lineLimit(1)
                                            Spacer(minLength: 4)
                                            Text(item.source == .autoShotReview
                                                ? strings.bi("自动点评", "Auto Review")
                                                : strings.bi("深度分析", "In-Depth"))
                                                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                                                .foregroundStyle(theme.muted)
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                        .hoyiSurface(isSelected ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
                                    }
                                    .buttonStyle(.hoyiChrome(scaleOnPress: false))
                                }
                            }
                            .padding(.top, 2)
                        } else if let onlyReport = selectedAiReport {
                            Text(strings.bi(
                                "将附带：\(onlyReport.title)",
                                "Includes: \(onlyReport.title)"
                            ))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                        }
                    }
                }
            }
        }
    }

    private var curvesToggleCard: some View {
        HoyiGroupedSection(
            title: strings("share_workbench_section_curves"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 10
        ) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    optionChip(title: strings("shot_share_curve_pressure"), isOn: options.showPressure) {
                        var next = options; next.showPressure.toggle(); persistOptions(next)
                    }
                    optionChip(title: strings("shot_share_curve_water"), isOn: options.showWaterFlow) {
                        var next = options; next.showWaterFlow.toggle(); persistOptions(next)
                    }
                }
                HStack(spacing: 8) {
                    optionChip(title: strings("shot_share_curve_flow"), isOn: options.showScaleFlow) {
                        var next = options; next.showScaleFlow.toggle(); persistOptions(next)
                    }
                    optionChip(title: strings("shot_share_curve_temp"), isOn: options.showTemperature) {
                        var next = options; next.showTemperature.toggle(); persistOptions(next)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func optionChip(
        title: String,
        isOn: Bool,
        accessibilityId: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .hoyiTypography(.caption, weightOverride: isOn ? 700 : 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(isOn
            ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))

        if let accessibilityId {
            button.accessibilityIdentifier(accessibilityId)
        } else {
            button
        }
    }

    private func feedbackBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isError ? theme.alarm : theme.success)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
            Spacer(minLength: 0)
        }
        .padding(12)
        .hoyiSurface(isError ? .semanticWarning : .card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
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
        copyHapticTrigger &+= 1
    }

    private func triggerCsvExport() {
        guard !samples.isEmpty else {
            feedbackMessage = strings("shot_share_csv_empty")
            feedbackIsError = true
            return
        }
        // CSV export is strictly 100% raw unsmoothed samples (with conditional 7th column `lever_opening_pct`).
        let csv = Self.formatRawShotCSV(samples)
        csvDocument = ShotCsvFileDocument(content: csv)
        showingCsvExporter = true
    }

    private nonisolated static func formatRawShotCSV(_ points: [ShotPoint]) -> String {
        let hasLeverOpening = points.contains { $0.leverOpeningPercent != nil }
        guard hasLeverOpening else {
            return ShotCsvExporter.formatCSV(points)
        }
        let posix = Locale(identifier: "en_US_POSIX")
        let validTempRangeC: ClosedRange<Double> = 40.0...120.0
        var lines: [String] = ["\(ShotCsvExporter.header),lever_opening_pct"]
        lines.reserveCapacity(points.count + 1)

        for point in points where point.elapsedMs >= 0 {
            let sec = String(format: "%.2f", locale: posix, Double(point.elapsedMs) / 1000.0)
            let pressure: String
            if let bar = point.chartPressureBar, bar >= 0 {
                pressure = String(format: "%.2f", locale: posix, bar)
            } else {
                pressure = ""
            }
            let waterFlow = point.brewing == false
                ? ""
                : String(format: "%.2f", locale: posix, Double(point.machineFlowTenthsMlPerSecond) / 10.0)
            let weight = point.weightHundredthsGram
                .map { String(format: "%.2f", locale: posix, Double($0) / 100.0) } ?? ""
            let scaleFlow = point.scaleFlowHundredths
                .map { String(format: "%.2f", locale: posix, Double($0) / 100.0) } ?? ""
            let tempC = point.displayTemperatureC
            let temp = validTempRangeC.contains(tempC)
                ? String(format: "%.1f", locale: posix, tempC)
                : ""
            let lever: String
            if point.brewing != false, let pct = point.leverOpeningPercent, (0...100).contains(pct) {
                lever = "\(pct)"
            } else {
                lever = ""
            }
            lines.append("\(sec),\(pressure),\(waterFlow),\(weight),\(scaleFlow),\(temp),\(lever)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private func renderPosterOffscreenAsync() async {
        let input = buildRenderInput()
        let currentOptions = options
        await Task.yield()
        guard !Task.isCancelled else { return }

        let image = PosterCardRenderer.renderShotShare(input: input, options: currentOptions)
        guard !Task.isCancelled else { return }
        renderedImage = image

        let png: Data? = await Task.detached(priority: .userInitiated) {
            PosterCardRenderer.pngData(for: image)
        }.value
        guard !Task.isCancelled else { return }

        let previousURL = renderedPngURL
        if let png {
            renderGeneration &+= 1
            let safeShotPrefix = String(entry.id.filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(8))
            let shotToken = safeShotPrefix.isEmpty ? "shot" : safeShotPrefix
            let nonce = String(UUID().uuidString.prefix(6)).lowercased()
            let fileName = "openhoyi-shot-poster-\(dateSlug)-\(shotToken)-\(currentOptions.theme.rawValue)-\(renderGeneration)-\(nonce).png"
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
        let attachedReport = options.includeAiReport ? selectedAiReport : nil
        return store.buildShotShareRenderInput(
            for: entry,
            samples: samples,
            shopSignature: shopSignature,
            aiReportTitle: attachedReport?.title,
            aiReportMarkdown: attachedReport?.markdownBody,
            aiReportModelLabel: attachedReport?.modelLabel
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
            tastingNote: input.tastingNote,
            aiReportTitle: input.aiReportTitle,
            aiReportText: input.aiReportMarkdown
        )
    }
}
