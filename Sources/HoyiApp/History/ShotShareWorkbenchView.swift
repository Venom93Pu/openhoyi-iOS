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
    @State private var showingVisualizerSheet: Bool = false
    @State private var showingFullPreview: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var copyHapticTrigger: Int = 0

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
        store.pageBackgroundConfig.isPhoto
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
        "\(entry.id)|\(samples.count)|\(store.chartAdaptiveSmoothingEnabled)|\(options.theme.rawValue)|\(options.showBeanFlavor)|\(options.showNotes)|\(options.showSignature)|\(options.includeRecipeQr)|\(options.showPressure)|\(options.showWaterFlow)|\(options.showScaleFlow)|\(options.showTemperature)|\(shopSignature)|\(store.language.rawValue)"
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
                    Text("\(shopSignature.count)/\(ShotShareRenderInput.maxShopSignatureLength)")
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
    }

    private var curvesToggleCard: some View {
        HoyiGroupedSection(
            title: strings("share_workbench_section_curves"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 10
        ) {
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
    }

    private func optionChip(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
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

    private nonisolated static func smoothedPosterSamples(
        _ rawSamples: [ShotPoint],
        using smoother: any ChartDisplaySmoothingPolicy
    ) -> [ShotPoint] {
        guard smoother.isEnabled, rawSamples.count >= 3 else { return rawSamples }
        let sorted = rawSamples.filter { $0.elapsedMs >= 0 }.sorted { $0.elapsedMs < $1.elapsedMs }
        guard sorted.count >= 3 else { return rawSamples }

        let validTempRangeC: ClosedRange<Double> = 40.0...120.0
        let maxGapMs: Int64 = LiveChartProjection.maxGapMs

        func smoothChannel(
            metric: LiveChartMetric,
            extract: (ShotPoint) -> Double?
        ) -> [Int: Double] {
            var smoothedByIndex: [Int: Double] = [:]
            var segIndices: [Int] = []
            var segValues: [ChartValue] = []
            var prevMs: Int64?

            func flush() {
                defer {
                    segIndices.removeAll(keepingCapacity: true)
                    segValues.removeAll(keepingCapacity: true)
                }
                guard !segValues.isEmpty else { return }
                let smoothed = smoother.smoothStaticSegment(segValues, metric: metric, decimate: false)
                guard smoothed.count == segIndices.count else { return }
                for (offset, idx) in segIndices.enumerated() {
                    smoothedByIndex[idx] = smoothed[offset].value
                }
            }

            for (idx, pt) in sorted.enumerated() {
                guard let val = extract(pt), val.isFinite else {
                    flush()
                    prevMs = nil
                    continue
                }
                if let prior = prevMs, pt.elapsedMs - prior > maxGapMs {
                    flush()
                }
                segIndices.append(idx)
                segValues.append(ChartValue(elapsedMs: pt.elapsedMs, value: val))
                prevMs = pt.elapsedMs
            }
            flush()
            return smoothedByIndex
        }

        let pressureMap = smoothChannel(metric: .pressure) { $0.chartPressureBar.flatMap { $0 >= 0 ? $0 : nil } }
        let waterFlowMap = smoothChannel(metric: .waterFlow) { $0.chartWaterFlowMlPerSecond }
        let scaleFlowMap = smoothChannel(metric: .flow) { $0.scaleFlowHundredths.map { Double($0) / 100.0 } }
        let weightMap = smoothChannel(metric: .weight) { $0.weightHundredthsGram.map { Double($0) / 100.0 } }
        let tempMap = smoothChannel(metric: .temperature) {
            let t = $0.displayTemperatureC
            return validTempRangeC.contains(t) ? t : nil
        }

        return sorted.enumerated().map { idx, pt in
            let pTenths = pressureMap[idx].map { max(0, Int(($0 * 10.0).rounded())) } ?? pt.pressureTenthsBar
            let wfTenths = waterFlowMap[idx].map { max(0, Int(($0 * 10.0).rounded())) } ?? pt.machineFlowTenthsMlPerSecond
            let sfHundredths = scaleFlowMap[idx].map { Int(($0 * 100.0).rounded()) } ?? pt.scaleFlowHundredths
            let wHundredths = weightMap[idx].map { Int(($0 * 100.0).rounded()) } ?? pt.weightHundredthsGram
            let smoothedTemp = tempMap[idx]
            let tempHundredths = smoothedTemp.map { Int(($0 * 100.0).rounded()) } ?? pt.temperatureHundredthsC
            // When temperature was smoothed from `displayTemperatureC`, pass `nil` compensation so
            // `PosterCardRenderer` does not double-apply temperature compensation.
            let compensation = smoothedTemp != nil ? nil : pt.brewCompensationTenthsC

            return ShotPoint(
                elapsedMs: pt.elapsedMs,
                pressureTenthsBar: pTenths,
                machineFlowTenthsMlPerSecond: wfTenths,
                waterTenthsMl: pt.waterTenthsMl,
                temperatureHundredthsC: tempHundredths,
                weightHundredthsGram: wHundredths,
                scaleFlowHundredths: sfHundredths,
                brewing: pt.brewing,
                statusBits: pt.statusBits,
                beverageHundredthsGram: pt.beverageHundredthsGram,
                beverageSource: pt.beverageSource,
                beverageSegmentId: pt.beverageSegmentId,
                brewCompensationTenthsC: compensation,
                leverOpeningPercent: pt.leverOpeningPercent
            )
        }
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

        let posterSamples = Self.smoothedPosterSamples(samples, using: store.chartDisplaySmoother)

        return ShotShareRenderInput(
            curveName: curveName,
            dateText: dateDisplayText,
            status: entry.status == .unknown ? strings.bi("结果未确认", "Unconfirmed") : nil,
            doseText: doseText,
            yieldText: yieldText,
            ratioText: ratioText,
            durationText: durationText,
            peakPressureText: peakPressureText,
            waterText: waterText,
            temperatureText: temperatureText,
            samples: posterSamples,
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
