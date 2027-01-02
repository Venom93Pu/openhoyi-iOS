import HoyiData
import HoyiPresentation
import Photos
import SwiftUI
import UIKit

/// Identifiable routing payload used to present `AiReportShareWorkbenchView` cleanly from
/// AI chat bubbles, History detail cards, Extraction completion review sheets, or synced report lists.
struct AiReportShareSheetPayload: Identifiable, Equatable {
    let id: String
    let title: String
    let markdownBody: String
    let createdAtMs: Int64
    let modelName: String?
    let initialShotId: String?
    let associatedReports: [AiAssociatedReportItem]
    let initialSelectedReportId: String?

    init(
        id: String = UUID().uuidString.lowercased(),
        title: String,
        markdownBody: String,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        modelName: String? = nil,
        initialShotId: String? = nil,
        associatedReports: [AiAssociatedReportItem] = [],
        initialSelectedReportId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.markdownBody = markdownBody
        self.createdAtMs = createdAtMs
        self.modelName = modelName
        self.initialShotId = initialShotId
        self.associatedReports = associatedReports
        self.initialSelectedReportId = initialSelectedReportId
    }
}

/// Porcelain/Obsidian 1080px HD long-image export workbench for AI coffee analysis reports.
///
/// Features:
/// - Real-time asynchronous off-screen rendering & PNG encoding with tap-to-open scrollable full preview.
/// - One-tap PNG `ShareLink`, Save to Photo Library (with add-only authorization & clear feedback),
///   and clean plain-text copy (zero raw Markdown markers).
/// - Toggleable curve attachment (with inline recent-shot picker when unbound), bean/tasting card,
///   puck physics summary, and bar signature.
struct AiReportShareWorkbenchView: View {
    let store: AppShellStore
    let initialTitle: String
    let initialMarkdownBody: String
    let initialCreatedAtMs: Int64
    let initialModelName: String?
    let initialShotId: String?
    let associatedReports: [AiAssociatedReportItem]
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var options: AiReportShareOptions
    @State private var selectedReportId: String?
    @State private var selectedShotId: String?
    @State private var loadedSamplesByShotId: [String: [ShotPoint]] = [:]
    @State private var loadedKeyframesByCacheKey: [String: [AiReportPosterKeyframeImage]] = [:]
    @State private var isExtractingKeyframes: Bool = false
    @State private var shopSignature: String
    @State private var lastSavedShopSignature: String
    @State private var didEditShopSignature: Bool = false

    @State private var renderedImage: UIImage?
    @State private var renderedPngURL: URL?
    @State private var wasTruncatedAtHeightCap: Bool = false
    @State private var omittedBlockCount: Int = 0
    @State private var isRendering: Bool = false
    @State private var renderGeneration: Int = 0

    @State private var showingFullPreview: Bool = false
    @State private var showingShotPickerSheet: Bool = false
    @State private var isSavingToPhotos: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false
    @State private var hapticSuccessTrigger: Int = 0

    init(
        store: AppShellStore,
        title: String,
        markdownBody: String,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000),
        modelName: String? = nil,
        initialShotId: String? = nil,
        associatedReports: [AiAssociatedReportItem] = [],
        initialSelectedReportId: String? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.store = store
        self.initialTitle = title
        self.initialMarkdownBody = markdownBody
        self.initialCreatedAtMs = createdAtMs
        self.initialModelName = modelName
        self.initialShotId = initialShotId
        self.associatedReports = associatedReports
        self.onDismiss = onDismiss

        let resolvedShotId: String? = {
            if let initialShotId, store.historyEntries.contains(where: { $0.id == initialShotId }) {
                return initialShotId
            }
            return nil
        }()

        let initialHasReadyVideo = resolvedShotId.map { store.hasReadyShotVideo(forShotId: $0) } ?? false
        var defaultOptions = AiReportShareOptions(
            theme: store.shotShareOptions.theme,
            includeShotCurve: resolvedShotId != nil,
            includeBeanAndTasting: resolvedShotId != nil,
            includePhysicsSummary: resolvedShotId != nil,
            includeSignature: store.shotShareOptions.showSignature,
            includeShotVideoKeyframes: initialHasReadyVideo
        )
        if resolvedShotId == nil {
            defaultOptions.includeShotCurve = false
            defaultOptions.includeBeanAndTasting = false
            defaultOptions.includePhysicsSummary = false
            defaultOptions.includeShotVideoKeyframes = false
        }
        _options = State(initialValue: defaultOptions)
        _selectedShotId = State(initialValue: resolvedShotId)
        let resolvedInitialReportId: String? = {
            if let initialSelectedReportId,
               associatedReports.contains(where: { $0.id == initialSelectedReportId }) {
                return initialSelectedReportId
            }
            return associatedReports.first?.id
        }()
        _selectedReportId = State(initialValue: resolvedInitialReportId)

        let defaultSig = store.todayMenuSnapshot.sharedShopSignature
            ?? store.todayMenuSnapshot.customBarSignature
            ?? ""
        let initialSig = String(defaultSig.prefix(ShotShareRenderInput.maxShopSignatureLength))
        _shopSignature = State(initialValue: initialSig)
        _lastSavedShopSignature = State(initialValue: initialSig)
    }

    init(
        store: AppShellStore,
        payload: AiReportShareSheetPayload,
        onDismiss: (() -> Void)? = nil
    ) {
        self.init(
            store: store,
            title: payload.title,
            markdownBody: payload.markdownBody,
            createdAtMs: payload.createdAtMs,
            modelName: payload.modelName,
            initialShotId: payload.initialShotId,
            associatedReports: payload.associatedReports,
            initialSelectedReportId: payload.initialSelectedReportId,
            onDismiss: onDismiss
        )
    }

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var activeReportItem: AiAssociatedReportItem? {
        guard !associatedReports.isEmpty else { return nil }
        if let id = selectedReportId, let match = associatedReports.first(where: { $0.id == id }) {
            return match
        }
        return associatedReports.first
    }

    private var effectiveTitle: String {
        if let item = activeReportItem, !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return item.title
        }
        return initialTitle
    }

    private var effectiveMarkdownBody: String {
        if let item = activeReportItem {
            return item.markdownBody
        }
        return initialMarkdownBody
    }

    private var effectiveCreatedAtMs: Int64 {
        if let item = activeReportItem, item.createdAtMs > 0 {
            return item.createdAtMs
        }
        return initialCreatedAtMs
    }

    private var effectiveModelName: String? {
        if let item = activeReportItem, let model = item.modelLabel, !model.isEmpty {
            return model
        }
        return initialModelName
    }

    private var selectedShotEntry: ShotHistoryEntry? {
        guard let id = selectedShotId else { return nil }
        return store.historyEntries.first(where: { $0.id == id })
    }

    private var selectedShotSamples: [ShotPoint] {
        guard let id = selectedShotId else { return [] }
        return loadedSamplesByShotId[id] ?? []
    }

    private var selectedShotVideoSignature: String? {
        guard let id = selectedShotId else { return nil }
        return store.readyShotVideoSignature(forShotId: id)
    }

    private var selectedShotHasReadyVideo: Bool {
        selectedShotVideoSignature != nil
    }

    private var keyframeExtractionKey: String? {
        guard let shotId = selectedShotId,
              let videoSig = selectedShotVideoSignature else {
            return nil
        }
        let reportToken = activeReportItem?.id ?? "primary"
        return "\(shotId)|\(videoSig)|\(reportToken)|\(store.language.rawValue)"
    }

    private var selectedShotVideoKeyframes: [AiReportPosterKeyframeImage] {
        guard let key = keyframeExtractionKey else { return [] }
        return loadedKeyframesByCacheKey[key] ?? []
    }

    private var recentSelectableShots: [ShotHistoryEntry] {
        let nonEmpty = store.baseVisibleHistoryEntries.filter {
            $0.status == .ended && !store.emptySampleHistoryIds.contains($0.id)
        }
        if !nonEmpty.isEmpty {
            return Array(nonEmpty.prefix(25))
        }
        return Array(store.baseVisibleHistoryEntries.prefix(25))
    }

    private var dateDisplayText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(effectiveCreatedAtMs) / 1_000.0))
    }

    private var dateSlug: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(effectiveCreatedAtMs) / 1_000.0))
    }

    private var renderRequestKey: String {
        let shotToken = selectedShotId ?? "none"
        let sampleCount = selectedShotSamples.count
        let reportToken = activeReportItem?.id ?? "primary"
        let videoSig = selectedShotVideoSignature ?? "novideo"
        let keyframeCount = selectedShotVideoKeyframes.count
        return "\(reportToken)|\(shotToken)|\(sampleCount)|\(videoSig)|\(options.theme.rawValue)|\(options.includeShotCurve)|\(options.includeBeanAndTasting)|\(options.includePhysicsSummary)|\(options.includeShotVideoKeyframes)|\(keyframeCount)|\(options.includeSignature)|\(shopSignature)|\(store.chartAdaptiveSmoothingEnabled)|\(store.language.rawValue)"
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

                    if associatedReports.count > 1 {
                        reportSourceSwitcherCard.hoyiTypeBoundary()
                    }

                    optionsCard.hoyiTypeBoundary()
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.bottom, 28)
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .hoyiHaptic(.success, trigger: hapticSuccessTrigger)
            .navigationTitle(strings.bi("分享 AI 分析报告", "Share AI Report"))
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
                    .accessibilityIdentifier("ai_report_share_close_button")
                }
            }
            .onChange(of: selectedShotId) { _, newShotId in
                if let newShotId {
                    options.includeShotVideoKeyframes = store.hasReadyShotVideo(forShotId: newShotId)
                } else {
                    options.includeShotVideoKeyframes = false
                }
            }
            .onChange(of: selectedShotHasReadyVideo) { _, hasVideo in
                if !hasVideo {
                    options.includeShotVideoKeyframes = false
                }
            }
            .task(id: selectedShotId) {
                guard let shotId = selectedShotId, loadedSamplesByShotId[shotId] == nil else { return }
                let fetched = await store.loadShotSamples(shotId: shotId)
                guard !Task.isCancelled else { return }
                loadedSamplesByShotId[shotId] = fetched
            }
            .task(id: keyframeExtractionKey) {
                guard let key = keyframeExtractionKey,
                      let shotId = selectedShotId,
                      loadedKeyframesByCacheKey[key] == nil else {
                    return
                }
                isExtractingKeyframes = true
                defer { isExtractingKeyframes = false }

                let samples: [ShotPoint]
                if let cached = loadedSamplesByShotId[shotId] {
                    samples = cached
                } else {
                    let fetched = await store.loadShotSamples(shotId: shotId)
                    guard !Task.isCancelled else { return }
                    loadedSamplesByShotId[shotId] = fetched
                    samples = fetched
                }

                let physicsSummary: ShotPhysicsSummary? = {
                    guard let shot = selectedShotEntry, !samples.isEmpty else { return nil }
                    return ShotPhysicsDiagnostics.analyze(
                        points: samples,
                        curve: store.physicsCurveReference(for: shot.curveId)
                    ).summary
                }()

                let frames = await store.extractPosterShotVideoKeyframes(
                    shotId: shotId,
                    reportText: effectiveMarkdownBody,
                    maxCount: 4,
                    isChinese: store.language == .chinese,
                    samples: samples,
                    physicsSummary: physicsSummary
                )
                guard !Task.isCancelled else { return }
                if loadedKeyframesByCacheKey.count >= 3 {
                    loadedKeyframesByCacheKey.removeAll()
                }
                loadedKeyframesByCacheKey[key] = frames
            }
            .task(id: renderRequestKey) {
                if renderedImage != nil {
                    try? await Task.sleep(for: .milliseconds(180))
                    guard !Task.isCancelled else { return }
                }
                if didEditShopSignature && shopSignature != lastSavedShopSignature {
                    let sigToPersist = shopSignature
                    let saved = await store.updateShotPrintShopSignature(sigToPersist)
                    guard !Task.isCancelled else { return }
                    if saved {
                        lastSavedShopSignature = sigToPersist
                        didEditShopSignature = false
                    }
                }
                await renderLongImageAsync()
            }
            .onDisappear {
                if let url = renderedPngURL {
                    try? FileManager.default.removeItem(at: url)
                }
                if didEditShopSignature && shopSignature != lastSavedShopSignature {
                    let pending = shopSignature
                    let targetStore = store
                    Task { @MainActor in
                        await targetStore.updateShotPrintShopSignature(pending)
                    }
                }
            }
            .sheet(isPresented: $showingFullPreview) {
                fullPreviewSheet
            }
            .sheet(isPresented: $showingShotPickerSheet) {
                shotPickerSheet
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_report_share_workbench")
    }

    // MARK: - Live Long-Image Preview

    private var previewCard: some View {
        HoyiGroupedSection(
            title: strings.bi("高清长图预览", "Long Image Preview"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            Button {
                if renderedImage != nil {
                    showingFullPreview = true
                }
            } label: {
                ZStack(alignment: .bottomTrailing) {
                    if let renderedImage {
                        Image(uiImage: renderedImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 360)
                            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                            )

                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                            Text(strings.bi("查看完整长图", "Full Preview"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        }
                        .foregroundStyle(theme.onPrimary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule(style: .continuous).fill(theme.ink.opacity(0.78)))
                        .padding(10)
                    } else {
                        VStack(spacing: 10) {
                            ProgressView()
                            Text(strings.bi("正在排版高清长图…", "Rendering HD long poster…"))
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                        }
                        .frame(maxWidth: .infinity, minHeight: 220)
                    }
                }
            }
            .buttonStyle(.hoyiChrome(scaleOnPress: false))
            .accessibilityIdentifier("ai_report_share_preview_button")
            .accessibilityLabel(strings.bi("点击全屏滚动预览长图", "Tap to view full scrollable long image"))

            if wasTruncatedAtHeightCap {
                HoyiInlineFooterNote(
                    text: strings.bi(
                        omittedBlockCount > 0
                            ? "报告篇幅较长，长图已保留核心前文（余下 \(omittedBlockCount) 段可点「复制文字」获取全文）。"
                            : "报告篇幅较长，长图已按安全尺寸生成；如需完整全文请点「复制文字」。",
                        omittedBlockCount > 0
                            ? "Long report capped at safe image height (\(omittedBlockCount) more sections available via Copy Text)."
                            : "Long report capped at safe image height; use Copy Text for the full text."
                    ),
                    warning: false
                )
            }
        }
    }

    // MARK: - Primary Actions (Share PNG / Save to Photos / Copy Text)

    private var actionsCard: some View {
        HoyiGroupedSection(photoWallpaper: isPhotoWallpaper, contentPadding: 12, spacing: 10) {
            if let pngURL = renderedPngURL {
                ShareLink(
                    item: pngURL,
                    preview: SharePreview(effectiveTitle, image: Image(uiImage: renderedImage ?? UIImage()))
                ) {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                        Text(strings.bi("分享长图", "Share Long Image"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    }
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(
                        RoundedRectangle(cornerRadius: theme.primaryActionRadius, style: .continuous)
                            .fill(theme.primary)
                    )
                }
                .accessibilityIdentifier("ai_report_share_png_link")
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi("正在准备长图…", "Preparing image…"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
                .hoyiSurface(.innerCell, cornerRadius: theme.primaryActionRadius, photoWallpaper: isPhotoWallpaper)
            }

            HStack(spacing: 10) {
                Button {
                    Task { await saveRenderedImageToPhotoLibrary() }
                } label: {
                    HStack(spacing: 6) {
                        if isSavingToPhotos {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "photo.badge.arrow.down")
                                .font(.system(size: 14, weight: .medium))
                        }
                        Text(strings.bi("保存到相册", "Save to Photos"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(renderedImage == nil || isSavingToPhotos || isRendering)
                .accessibilityIdentifier("ai_report_share_save_photos_button")

                Button {
                    copyPlainTextReport()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 14, weight: .medium))
                        Text(strings.bi("复制文字", "Copy Text"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("ai_report_share_copy_text_button")
            }
        }
    }

    // MARK: - Optional Associated Report Switcher

    private var reportSourceSwitcherCard: some View {
        HoyiGroupedSection(
            title: strings.bi("选择报告内容", "Report Source"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            VStack(spacing: 8) {
                ForEach(associatedReports) { item in
                    let isSelected = activeReportItem?.id == item.id
                    Button {
                        selectedReportId = item.id
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(isSelected ? theme.primary : theme.muted)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .hoyiTypography(.auxiliary, weightOverride: isSelected ? 700 : 500)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                Text(item.source == .autoShotReview
                                    ? strings.bi("单杯自动点评", "Auto Shot Review")
                                    : (item.modelLabel ?? strings.bi("深度分析报告", "In-Depth Analysis")))
                                    .hoyiTypography(.caption, singleLine: true)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .hoyiSurface(isSelected ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
                    }
                    .buttonStyle(.hoyiChrome(scaleOnPress: false))
                }
            }
        }
    }

    // MARK: - Options Control Section (Non-Lazy, >=48pt Touch Targets)

    private var optionsCard: some View {
        HoyiGroupedSection(
            title: strings.bi("版式与组合内容", "Style & Sections"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 12
        ) {
            Picker(strings("share_workbench_section_style"), selection: $options.theme) {
                Text(strings("share_workbench_style_porcelain")).tag(ShareCardTheme.porcelain)
                Text(strings("share_workbench_style_obsidian")).tag(ShareCardTheme.obsidian)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 48)
            .accessibilityIdentifier("ai_report_share_theme_picker")

            HoyiHairlineDivider()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    optionChip(
                        title: strings.bi("附带萃取曲线与参数", "Shot Curve & KPIs"),
                        isOn: options.includeShotCurve,
                        id: "ai_report_toggle_curve"
                    ) {
                        options.includeShotCurve.toggle()
                        if options.includeShotCurve && selectedShotId == nil {
                            if let first = recentSelectableShots.first {
                                selectedShotId = first.id
                            } else {
                                showingShotPickerSheet = true
                            }
                        }
                    }

                    optionChip(
                        title: strings.bi("附带豆种与品鉴", "Bean & Tasting"),
                        isOn: options.includeBeanAndTasting,
                        id: "ai_report_toggle_bean"
                    ) {
                        options.includeBeanAndTasting.toggle()
                        if options.includeBeanAndTasting && selectedShotId == nil,
                           let first = recentSelectableShots.first {
                            selectedShotId = first.id
                        }
                    }
                }

                HStack(spacing: 8) {
                    optionChip(
                        title: strings.bi("附带粉饼状态摘要", "Puck Summary"),
                        isOn: options.includePhysicsSummary,
                        id: "ai_report_toggle_physics"
                    ) {
                        options.includePhysicsSummary.toggle()
                        if options.includePhysicsSummary && selectedShotId == nil,
                           let first = recentSelectableShots.first {
                            selectedShotId = first.id
                        }
                    }

                    optionChip(
                        title: strings.bi("附带吧台署名", "Bar Signature"),
                        isOn: options.includeSignature,
                        id: "ai_report_toggle_signature"
                    ) {
                        options.includeSignature.toggle()
                    }
                }

                videoKeyframesOptionRow.hoyiTypeBoundary()
            }

            if options.includeShotCurve
                || options.includeBeanAndTasting
                || options.includePhysicsSummary
                || options.includeShotVideoKeyframes {
                HoyiHairlineDivider()
                attachedShotSelectorRow
            }

            if options.includeSignature {
                HoyiHairlineDivider()
                signatureInputField
            }
        }
    }

    private var attachedShotSelectorRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.bi("关联的历史萃取杯", "Attached Extraction"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)

            Button {
                showingShotPickerSheet = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selectedShotEntry != nil ? theme.pressure : theme.muted)

                    VStack(alignment: .leading, spacing: 2) {
                        if let shot = selectedShotEntry {
                            Text(resolvedCurveName(for: shot))
                                .hoyiTypography(.auxiliary, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Text(shotMetaSubtitle(for: shot))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        } else {
                            Text(strings.bi("从最近历史记录中选一杯拼入长图", "Pick a recent shot to attach"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    Text(selectedShotEntry != nil ? strings.bi("更换", "Change") : strings.bi("选择", "Pick"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.primary)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
            }
            .buttonStyle(.hoyiChrome(scaleOnPress: false))
            .accessibilityIdentifier("ai_report_pick_shot_button")
        }
    }

    private var signatureInputField: some View {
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
    }

    private var videoKeyframesOptionRow: some View {
        let isAvailable = selectedShotHasReadyVideo
        let isOn = isAvailable && options.includeShotVideoKeyframes
        return Button {
            guard isAvailable else { return }
            options.includeShotVideoKeyframes.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                Text(strings.bi("无底关键帧", "Video Keyframes"))
                    .hoyiTypography(.caption, weightOverride: isOn ? 700 : 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                if !isAvailable {
                    Text(strings.bi("暂无本地视频", "No local video"))
                        .hoyiTypography(.navBottomLabel, singleLine: true)
                        .foregroundStyle(theme.muted)
                } else if isExtractingKeyframes {
                    ProgressView()
                        .controlSize(.mini)
                } else if !selectedShotVideoKeyframes.isEmpty {
                    Text(strings.bi(
                        "\(selectedShotVideoKeyframes.count) 帧",
                        selectedShotVideoKeyframes.count == 1 ? "1 frame" : "\(selectedShotVideoKeyframes.count) frames"
                    ))
                    .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                    .foregroundStyle(isOn ? theme.primary : theme.muted)
                    .monospacedDigit()
                }
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(isOn
            ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .disabled(!isAvailable)
        .opacity(isAvailable ? 1.0 : 0.55)
        .accessibilityIdentifier("ai_report_toggle_video_keyframes")
    }

    private func optionChip(
        title: String,
        isOn: Bool,
        id: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                Text(title)
                    .hoyiTypography(.caption, weightOverride: isOn ? 700 : 500, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(isOn
            ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .accessibilityIdentifier(id)
    }

    private func feedbackBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isError ? theme.alarm : theme.success)
            Text(message)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .hoyiSurface(isError ? .semanticWarning : .card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    // MARK: - Full-Screen Scrollable Long-Image Preview Sheet

    private var fullPreviewSheet: some View {
        NavigationStack {
            ScrollView(.vertical) {
                if let renderedImage {
                    Image(uiImage: renderedImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .padding(12)
                }
            }
            .background(theme.page)
            .navigationTitle(strings.bi("完整长图预览", "Full Long Image"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) {
                        showingFullPreview = false
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await saveRenderedImageToPhotoLibrary() }
                    } label: {
                        Image(systemName: "photo.badge.arrow.down")
                            .frame(minWidth: 48, minHeight: 48)
                    }
                    .disabled(renderedImage == nil || isSavingToPhotos)
                    .accessibilityLabel(strings.bi("保存到相册", "Save to Photos"))
                }
            }
        }
    }

    // MARK: - Recent Shot Picker Sheet

    private var shotPickerSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        selectedShotId = nil
                        options.includeShotCurve = false
                        options.includeBeanAndTasting = false
                        options.includePhysicsSummary = false
                        options.includeShotVideoKeyframes = false
                        showingShotPickerSheet = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selectedShotId == nil ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(selectedShotId == nil ? theme.primary : theme.muted)
                            Text(strings.bi("仅导出纯分析报告（不附带萃取杯）", "Report Only (No Attached Shot)"))
                                .hoyiTypography(.auxiliary, weightOverride: selectedShotId == nil ? 700 : 500)
                                .foregroundStyle(theme.ink)
                            Spacer()
                        }
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                        .hoyiSurface(selectedShotId == nil ? .selectedCard : .card, cornerRadius: theme.innerCellRadius)
                    }
                    .buttonStyle(.hoyiChrome(scaleOnPress: false))

                    if recentSelectableShots.isEmpty {
                        Text(strings.bi("暂无可附带的历史萃取记录。", "No saved extraction records yet."))
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                            .padding(.top, 8)
                    } else {
                        ForEach(recentSelectableShots, id: \.id) { shot in
                            let isSelected = selectedShotId == shot.id
                            let hasVideo = store.hasReadyShotVideo(forShotId: shot.id)
                            Button {
                                selectedShotId = shot.id
                                if !options.includeShotCurve
                                    && !options.includeBeanAndTasting
                                    && !options.includePhysicsSummary
                                    && !hasVideo {
                                    options.includeShotCurve = true
                                }
                                showingShotPickerSheet = false
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(isSelected ? theme.primary : theme.muted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(resolvedCurveName(for: shot))
                                            .hoyiTypography(.auxiliary, weightOverride: isSelected ? 700 : 550)
                                            .foregroundStyle(theme.ink)
                                            .lineLimit(1)
                                        Text(shotMetaSubtitle(for: shot))
                                            .hoyiTypography(.caption, singleLine: true)
                                            .foregroundStyle(theme.muted)
                                            .monospacedDigit()
                                    }
                                    Spacer(minLength: 4)
                                    if hasVideo {
                                        Image(systemName: "video.fill")
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(isSelected ? theme.primary : theme.muted)
                                            .accessibilityLabel(strings.bi("含无底视频", "Has bottomless video"))
                                    }
                                }
                                .padding(.horizontal, 14)
                                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                                .hoyiSurface(isSelected ? .selectedCard : .card, cornerRadius: theme.innerCellRadius)
                            }
                            .buttonStyle(.hoyiChrome(scaleOnPress: false))
                        }
                    }
                }
                .padding(16)
            }
            .background(theme.page)
            .navigationTitle(strings.bi("选择要拼入的历史杯", "Attach Historical Shot"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("share_workbench_close")) {
                        showingShotPickerSheet = false
                    }
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
        }
    }

    // MARK: - Rendering, Copy & Save Helpers

    private func buildRenderInput() -> AiReportShareInput {
        let shotInput: ShotShareRenderInput? = selectedShotEntry.map { shot in
            store.buildShotShareRenderInput(
                for: shot,
                samples: selectedShotSamples,
                shopSignature: shopSignature
            )
        }

        let physicsSummary: ShotPhysicsSummary? = {
            guard let shot = selectedShotEntry, !selectedShotSamples.isEmpty else { return nil }
            return ShotPhysicsDiagnostics.analyze(
                points: selectedShotSamples,
                curve: store.physicsCurveReference(for: shot.curveId)
            ).summary
        }()

        let trimmedSig = shopSignature.trimmingCharacters(in: .whitespacesAndNewlines)

        return AiReportShareInput(
            title: effectiveTitle,
            markdownBody: effectiveMarkdownBody,
            dateText: dateDisplayText,
            modelName: effectiveModelName,
            shotInput: shotInput,
            physicsSummary: physicsSummary,
            shopSignature: trimmedSig.isEmpty ? nil : trimmedSig,
            language: store.language,
            shotVideoKeyframes: options.includeShotVideoKeyframes ? selectedShotVideoKeyframes : []
        )
    }

    private func renderLongImageAsync() async {
        isRendering = true
        defer { isRendering = false }

        let input = buildRenderInput()
        let currentOptions = options
        await Task.yield()
        guard !Task.isCancelled else { return }

        let result = AiReportPosterRenderer.renderLongImageWithMetadata(input: input, options: currentOptions)
        guard !Task.isCancelled else { return }
        renderedImage = result.image
        wasTruncatedAtHeightCap = result.wasTruncated
        omittedBlockCount = result.omittedBlockCount

        let imageForEncoding = result.image
        let pngData: Data? = await Task.detached(priority: .userInitiated) {
            AiReportPosterRenderer.pngData(for: imageForEncoding)
        }.value
        guard !Task.isCancelled else { return }

        let previousURL = renderedPngURL
        if let pngData {
            renderGeneration &+= 1
            let nonce = String(UUID().uuidString.prefix(6)).lowercased()
            let fileName = "openhoyi-ai-report-\(dateSlug)-\(currentOptions.theme.rawValue)-\(renderGeneration)-\(nonce).png"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            do {
                try pngData.write(to: url, options: .atomic)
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

    private func copyPlainTextReport() {
        let input = buildRenderInput()
        let text = AiReportPosterRenderer.plainTextExport(input: input, options: options)
        UIPasteboard.general.string = text
        feedbackMessage = strings.bi("已复制纯文本分析报告", "Copied plain-text report")
        feedbackIsError = false
        hapticSuccessTrigger &+= 1
    }

    private func saveRenderedImageToPhotoLibrary() async {
        guard let image = renderedImage else { return }
        isSavingToPhotos = true
        defer { isSavingToPhotos = false }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch status {
        case .authorized, .limited:
            do {
                try await PhotoLibraryImageSaver.save(image)
                feedbackMessage = strings.bi("长图已保存到系统相册", "Long image saved to Photos")
                feedbackIsError = false
                hapticSuccessTrigger &+= 1
            } catch {
                feedbackMessage = strings.bi(
                    "保存相册失败：\(error.localizedDescription)",
                    "Could not save to Photos: \(error.localizedDescription)"
                )
                feedbackIsError = true
            }
        case .denied, .restricted:
            feedbackMessage = strings.bi(
                "未获得相册写入权限，请在系统设置中允许 OpenHOYI 添加照片。",
                "Photo Library write access is denied. Allow Add Photos Only for OpenHOYI in Settings."
            )
            feedbackIsError = true
        case .notDetermined:
            feedbackMessage = strings.bi("尚未确认相册权限，请重试。", "Photo Library permission not granted yet.")
            feedbackIsError = true
        @unknown default:
            feedbackMessage = strings.bi("当前无法写入系统相册。", "Unable to write to Photo Library.")
            feedbackIsError = true
        }
    }

    private func resolvedCurveName(for entry: ShotHistoryEntry) -> String {
        store.factoryCurveCatalog?.curve(id: entry.curveId)?.name
            ?? store.allCurveLibraryItems.first(where: { $0.id == entry.curveId })?.name
            ?? entry.curveId
    }

    private func shotMetaSubtitle(for entry: ShotHistoryEntry) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var parts = [formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))]
        if let elapsed = entry.elapsedMs {
            parts.append(String(format: "%.1fs", Double(elapsed) / 1_000.0))
        }
        if let weight = entry.weightHundredthsGram {
            parts.append(String(format: "%.1fg", Double(weight) / 100.0))
        }
        if let beanName = store.brewJournalEntries[entry.id]?.notes.beanName,
           !beanName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            parts.append(beanName)
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - UIImageWriteToSavedPhotosAlbum Completion Bridge

@MainActor
private final class PhotoLibraryImageSaver: NSObject {
    private var continuation: CheckedContinuation<Void, Error>?
    private var retainedSelf: PhotoLibraryImageSaver?

    static func save(_ image: UIImage) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let saver = PhotoLibraryImageSaver()
            saver.continuation = continuation
            saver.retainedSelf = saver
            UIImageWriteToSavedPhotosAlbum(
                image,
                saver,
                #selector(PhotoLibraryImageSaver.image(_:didFinishSavingWithError:contextInfo:)),
                nil
            )
        }
    }

    @objc
    private func image(
        _ image: UIImage,
        didFinishSavingWithError error: Error?,
        contextInfo: UnsafeRawPointer?
    ) {
        let cont = continuation
        continuation = nil
        retainedSelf = nil
        if let error {
            cont?.resume(throwing: error)
        } else {
            cont?.resume(returning: ())
        }
    }
}
