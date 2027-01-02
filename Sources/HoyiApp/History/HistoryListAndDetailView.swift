import HoyiData
import HoyiPresentation
import SwiftUI

private enum HistoryChartDisplayMode: String, Equatable {
    case timeline
    case phasePortrait
}

private struct ClonedCurveEditorDraft: Identifiable {
    let id = UUID()
    let fitResult: CurveFitResult
    let sourceName: String
}

/// History list/detail view with:
/// - Proportional two-pane list/detail (`360pt` / `304pt` compact) on `>=840pt` (`decision.twoPaneAllowed`).
/// - Clean localized status pill + subtle raw status code & sample count metadata (de-duplicated).
/// - Unified 6+1 `LiveExtractionCanvasChart` static replay (`曲线 N/6` / `N/7`, shared right flow axis,
///   monochrome left-lever opening curve, and Settings-toggleable `#378` zero-phase smoothing) + `P–Q`
///   phase portrait toggle (bidirectional video cursor sync) + persistent uncalibrated scale notice.
/// - Single-shot consistency scorecard (`ShotConsistencyCardView`), Lever-to-Auto Schema 4 curve cloning
///   (`LeverToAutoCloneSheetView` -> `CurveEditorSheetHost`), and Blind A/B/C Cupping Lab entry.
/// - Inline `BrewJournal` tasting review (7 quick flavor chips, 3-tier 1/3/5 rating preserving synced 2/4),
///   one-tap bean deduction revert, dual-shot comparison, and ShotShare/CSV workbench triggers.
struct HistoryListAndDetailView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var loadedSamples: [ShotPoint] = []
    @State private var loadedStageMarkers: [ShotStageMarker] = []
    @State private var loadedShotId: String?
    @State private var loadedConsistencyReport: ShotConsistencyReport? = nil
    @State private var loadedConsistencyShotId: String? = nil
    @State private var chartDisplayMode: HistoryChartDisplayMode = .timeline
    @State private var showingNarrowDetail: Bool = false
    @State private var pendingDeleteEntry: ShotHistoryEntry?
    @State private var pendingRevertEntry: ShotHistoryEntry?
    @State private var showingCleanupEmptyDialog: Bool = false
    @State private var showingComparison: Bool = false
    @State private var showingShareWorkbench: Bool = false
    @State private var showingBlindCuppingLab: Bool = false
    @State private var showingCloneSheet: Bool = false
    @State private var queuedClonedCurveDraft: ClonedCurveEditorDraft? = nil
    @State private var pendingClonedCurveDraft: ClonedCurveEditorDraft? = nil
    @State private var aiReportSharePayload: AiReportShareSheetPayload? = nil
    @State private var showPhysicsOverlayOnMainChart: Bool = false
    @State private var filterCriteria = ShotHistoryFilterCriteria()
    @State private var videoCursorElapsedMs: Int64? = nil
    @State private var chartScrubSeekRequest: ShotVideoScrubSeekRequest? = nil
    @State private var chartScrubSeekCounter: UInt64 = 0
    @State private var externalVideoSeekRequest: ShotVideoSeekCommand? = nil
    @State private var expandedSavedReportIds: Set<String> = []
    @State private var pendingExternalMarkdownURL: URL? = nil
    @State private var activeKeyframeLightboxItem: AiImagePreviewLightboxItem? = nil
    @State private var availableKeyframeLightboxItem: AiImagePreviewLightboxItem? = nil
    @State private var keyframeLightboxShotId: String? = nil
    @State private var cachedCombinedVideoMoments: [ShotReviewVideoMoment] = []
    @State private var cachedAutoReviewMoments: [ShotReviewVideoMoment] = []
    @State private var cachedSavedReportMoments: [String: [ShotReviewVideoMoment]] = [:]
    @State private var cachedMomentsShotId: String? = nil

    // Inline BrewJournal review editor state (never mutated in View.body)
    @State private var loadedJournalShotId: String?
    @State private var reviewGrind: String = ""
    @State private var reviewExpectation: String = ""
    @State private var reviewTaste: String = ""
    @State private var reviewNextAdjustment: String = ""
    @State private var reviewRating: Int?
    @State private var showExpectationField: Bool = false
    @State private var reviewStatusMessage: String?
    @State private var reviewStatusIsError: Bool = false
    @State private var isSavingReview: Bool = false
    @State private var selectionHapticTrigger: Int = 0
    @State private var saveHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private static let quickFlavorTagKeys: [String] = [
        "review_tag_balanced",
        "review_tag_sweet",
        "review_tag_clean",
        "review_tag_body",
        "review_tag_sour",
        "review_tag_bitter",
        "review_tag_astringent",
    ]

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var sampleReloadKey: String {
        guard let entry = selectedEntry else { return "none" }
        return "\(entry.id)|\(entry.status.rawValue)|\(entry.endedAtMs ?? 0)|\(entry.weightHundredthsGram ?? -1)|\(store.selectedDestination == .history)"
    }

    private var consistencyExternalTriggerKey: String {
        "\(store.pinnedGhostShotId ?? "none")|\(store.historyEntries.count)"
    }

    private var videoMomentsRefreshKey: String {
        guard let entry = selectedEntry else { return "none" }
        let media = store.mediaRecord(forShotId: entry.id)
        let autoReview = store.shotReviewResult(for: entry.id)
        let reportDigest = store.aiAnalysisReports(forShotId: entry.id)
            .prefix(5)
            .map { "\($0.id):\($0.updatedAtMs)" }
            .joined(separator: ",")
        let sampleCount = loadedShotId == entry.id ? loadedSamples.count : -1
        let markerCount = loadedShotId == entry.id ? loadedStageMarkers.count : -1
        return [
            entry.id,
            "\(sampleCount)",
            "\(markerCount)",
            media?.sha256 ?? "no-media",
            media?.transferState.rawValue ?? "none",
            media?.calibrationState.rawValue ?? "none",
            "\(media?.effectiveVideoStartOffsetMs ?? 0)",
            "\(media?.durationMs ?? 0)",
            autoReview?.status.rawValue ?? "none",
            autoReview?.text ?? "",
            reportDigest,
            store.language.rawValue,
        ].joined(separator: "|")
    }

    private var keyframeLightboxRefreshKey: String {
        guard let entry = selectedEntry else { return "none" }
        let media = store.mediaRecord(forShotId: entry.id)
        return [
            entry.id,
            media?.sha256 ?? "no-media",
            media?.transferState.rawValue ?? "none",
            "\(media?.displayRotationDegrees ?? 0)",
            "\(media?.effectiveVideoStartOffsetMs ?? 0)",
            "\(store.selectedDestination == .history)",
            "\(store.activeAiWorkbenchRequest == nil)",
        ].joined(separator: "|")
    }

    private var displayedHistoryEntries: [ShotHistoryEntry] {
        let baseVisible = store.visibleHistoryEntries
        guard filterCriteria.isActive else { return baseVisible }
        let matchedIds = Set(
            ShotHistoryFilterEngine.filter(baseVisible.map(filterItem(for:)), criteria: filterCriteria)
                .map(\.id)
        )
        return baseVisible.filter { matchedIds.contains($0.id) }
    }

    private var selectedEntry: ShotHistoryEntry? {
        let visible = displayedHistoryEntries
        guard let id = store.selectedHistoryId else { return visible.first }
        return visible.first(where: { $0.id == id }) ?? visible.first
    }

    var body: some View {
        Group {
            if store.baseVisibleHistoryEntries.isEmpty {
                emptyState
            } else if decision.twoPaneAllowed {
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
            } else if showingNarrowDetail, selectedEntry != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            showingNarrowDetail = false
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 14, weight: .medium))
                                Text(strings("history_back_to_list"))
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
        .hoyiTypeBoundary()
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .hoyiHaptic(.selection, trigger: selectionHapticTrigger)
        .hoyiHaptic(.success, trigger: saveHapticTrigger)
        .onChange(of: selectedEntry?.id) { _, _ in
            videoCursorElapsedMs = nil
            chartScrubSeekRequest = nil
            externalVideoSeekRequest = nil
            loadedConsistencyReport = nil
            loadedConsistencyShotId = nil
            syncReviewDraftIfNeeded(force: false)
        }
        .task(id: sampleReloadKey) {
            syncReviewDraftIfNeeded(force: false)
            await loadSamplesForSelected()
        }
        .task(id: videoMomentsRefreshKey) {
            recomputeVideoMomentsCache()
        }
        .task(id: keyframeLightboxRefreshKey) {
            refreshAvailableKeyframeLightboxItem()
        }
        .task(id: consistencyExternalTriggerKey) {
            guard let entry = selectedEntry,
                  loadedShotId == entry.id,
                  !loadedSamples.isEmpty else {
                return
            }
            await recomputeConsistency(for: entry, samples: loadedSamples)
        }
        .hoyiTypeBoundary()
        .sheet(isPresented: $showingComparison) {
            if let entry = selectedEntry {
                comparisonSheetContent(for: entry)
            }
        }
        .sheet(isPresented: $showingShareWorkbench) {
            if let entry = selectedEntry {
                ShotShareWorkbenchView(
                    store: store,
                    entry: entry,
                    initialSamples: loadedShotId == entry.id ? loadedSamples : [],
                    initialStageMarkers: loadedShotId == entry.id ? loadedStageMarkers : [],
                    associatedReports: store.associatedAiReports(forShotId: entry.id)
                )
            }
        }
        .sheet(item: $aiReportSharePayload) { payload in
            AiReportShareWorkbenchView(
                store: store,
                payload: payload,
                onDismiss: { aiReportSharePayload = nil }
            )
        }
        .hoyiTypeBoundary()
        .sheet(isPresented: $showingBlindCuppingLab) {
            blindCuppingSheetContent()
        }
        .sheet(isPresented: $showingCloneSheet, onDismiss: {
            if let queued = queuedClonedCurveDraft {
                queuedClonedCurveDraft = nil
                pendingClonedCurveDraft = queued
            }
        }) {
            if let entry = selectedEntry {
                cloneSheetContent(for: entry)
            }
        }
        .sheet(item: $pendingClonedCurveDraft) { draft in
            clonedCurveEditorSheetContent(for: draft)
        }
        .fullScreenCover(item: $activeKeyframeLightboxItem) { item in
            AiImagePreviewLightboxView(
                item: item,
                isChinese: store.language == .chinese,
                onOpenShotVideo: nil
            )
        }
        .aiExternalLinkConfirmationAlert(pendingURL: $pendingExternalMarkdownURL)
        .hoyiTypeBoundary()
        .confirmationDialog(
            strings("history_revert_bean_title"),
            isPresented: Binding(
                get: { pendingRevertEntry != nil },
                set: { if !$0 { pendingRevertEntry = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(strings("history_revert_bean_confirm"), role: .destructive) {
                if let entry = pendingRevertEntry {
                    Task { await performRevertBeanShot(entry: entry) }
                }
                pendingRevertEntry = nil
            }
            Button(strings("curve_back"), role: .cancel) {
                pendingRevertEntry = nil
            }
        } message: {
            Text(strings("history_revert_bean_message"))
        }
        .confirmationDialog(
            strings("history_delete_confirm_title"),
            isPresented: Binding(
                get: { pendingDeleteEntry != nil },
                set: { if !$0 { pendingDeleteEntry = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(strings("history_delete_confirm_action"), role: .destructive) {
                if let entry = pendingDeleteEntry {
                    Task { await store.deleteHistoryEntry(id: entry.id) }
                }
                pendingDeleteEntry = nil
            }
            Button(strings("curve_back"), role: .cancel) {
                pendingDeleteEntry = nil
            }
        } message: {
            Text(strings("history_delete_confirm_message"))
        }
        .confirmationDialog(
            strings.bi("清理空记录", "Clean Empty Records"),
            isPresented: $showingCleanupEmptyDialog,
            titleVisibility: .visible
        ) {
            let count = store.cleanableEmptyHistoryIds.count
            Button(
                strings.bi("确认清理 \(count) 条空记录", "Delete \(count) Empty Records"),
                role: .destructive
            ) {
                showingCleanupEmptyDialog = false
                Task { _ = await store.cleanEmptyHistoryEntries() }
            }
            Button(strings("curve_back"), role: .cancel) {
                showingCleanupEmptyDialog = false
            }
        } message: {
            let count = store.cleanableEmptyHistoryIds.count
            Text(strings.bi(
                "将永久删除 \(count) 条无采样点历史记录。进行中、已写品鉴笔记或仍关联未撤销扣豆的记录将自动保留。",
                "Permanently delete \(count) history records with 0 samples. Active shots, records with tasting notes, or shots with active bean deductions are automatically kept."
            ))
        }
    }

    @ViewBuilder
    private func comparisonSheetContent(for entry: ShotHistoryEntry) -> some View {
        let view = DualShotComparisonView(
            store: store,
            initialShotA: entry,
            initialShotB: suggestedComparisonPartner(for: entry)
        )
        if #available(iOS 18.0, *) {
            view.presentationSizing(.page)
        } else {
            view
        }
    }

    @ViewBuilder
    private func blindCuppingSheetContent() -> some View {
        let view = BlindCuppingLabSheetView(
            store: store,
            photoWallpaper: isPhotoWallpaper,
            onDismiss: { showingBlindCuppingLab = false }
        )
        if #available(iOS 18.0, *) {
            view.presentationSizing(.page)
        } else {
            view
        }
    }

    @ViewBuilder
    private func cloneSheetContent(for entry: ShotHistoryEntry) -> some View {
        let curveName = resolvedCurveName(for: entry)
        let samples = loadedShotId == entry.id ? loadedSamples : []
        let view = LeverToAutoCloneSheetView(
            sourceEntry: entry,
            sourceName: curveName,
            samples: samples,
            photoWallpaper: isPhotoWallpaper,
            onOpenInEditor: { fitResult in
                queuedClonedCurveDraft = ClonedCurveEditorDraft(
                    fitResult: fitResult,
                    sourceName: curveName
                )
                showingCloneSheet = false
            },
            onDismiss: {
                queuedClonedCurveDraft = nil
                showingCloneSheet = false
            }
        )
        if #available(iOS 18.0, *) {
            view.presentationSizing(.page)
        } else {
            view
        }
    }

    @ViewBuilder
    private func clonedCurveEditorSheetContent(for draft: ClonedCurveEditorDraft) -> some View {
        let stageCount = draft.fitResult.profile.stages.count
        let rmseText = String(
            format: "%.2f",
            locale: Locale(identifier: "en_US_POSIX"),
            draft.fitResult.metrics.pressureRmseBar
        )
        let banner = strings.bi(
            "由「\(draft.sourceName)」拟合生成（\(stageCount) 段 · 压力误差 ±\(rmseText) bar）· 可微调后保存并套用试跑",
            "Fitted from \"\(draft.sourceName)\" (\(stageCount) stages · P RMSE ±\(rmseText) bar) · Fine-tune, then save or save & apply"
        )
        let view = CurveEditorSheetHost(
            store: store,
            original: nil,
            prefill: draft.fitResult.document,
            preservePrefillId: false,
            startInAdvancedMode: true,
            aiDraftBanner: banner,
            onSaved: { _ in
                saveHapticTrigger &+= 1
                pendingClonedCurveDraft = nil
            }
        )
        if #available(iOS 18.0, *) {
            view.presentationSizing(.page)
        } else {
            view
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 36, weight: .regular))
                .foregroundStyle(theme.muted)
            Text(strings("history_empty_title"))
                .hoyiTypography(.section, weightOverride: 700)
                .foregroundStyle(theme.ink)
            Text(strings("history_empty_message"))
                .hoyiTypography(.body)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                selectionHapticTrigger &+= 1
                showingBlindCuppingLab = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "flask.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text(strings.bi("盲测实验台", "Blind Cupping"))
                        .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                }
                .padding(.horizontal, 18)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .capsule))
            .accessibilityIdentifier("history_blind_cupping_button")
            .padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List Pane

    private var historyListThemeIdentity: String {
        "history|\(theme.isDark)|\(theme.isStudio)|\(theme.appearance.palette.rawValue)|\(store.language.rawValue)|\(store.fontSize.rawValue)"
    }

    private var listPane: some View {
        let baseEntries = store.visibleHistoryEntries
        let baseItems = baseEntries.map(filterItem(for:))
        let matchedItems = ShotHistoryFilterEngine.filter(baseItems, criteria: filterCriteria)
        let entriesToDisplay: [ShotHistoryEntry] = {
            guard filterCriteria.isActive else { return baseEntries }
            let matchedIds = Set(matchedItems.map(\.id))
            return baseEntries.filter { matchedIds.contains($0.id) }
        }()
        let summary = ShotHistoryFilterEngine.summarize(matchedItems)
        let beanOptions = ShotHistoryFilterEngine.distinctBeans(baseItems).map {
            HistoryFacetOption(id: $0.id, name: $0.name, count: $0.count)
        }
        let curveOptions = ShotHistoryFilterEngine.distinctCurves(baseItems).map {
            HistoryFacetOption(id: $0.id, name: $0.name, count: $0.count)
        }

        return VStack(alignment: .leading, spacing: decision.compactHome ? 8 : 10) {
            if decision.navigation == .rail {
                HStack {
                    Text(strings("ui_history"))
                        .hoyiTypography(.title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text(verbatim: filterCriteria.isActive
                        ? "\(entriesToDisplay.count)/\(baseEntries.count)"
                        : "\(entriesToDisplay.count)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }

            HistoryToolbarStrip(
                hideEmptySamples: store.hideEmptySampleHistory,
                hiddenEmptyCount: store.hiddenEmptyHistoryCount,
                cleanableEmptyCount: store.cleanableEmptyHistoryIds.count,
                isNavigationLocked: store.isNavigationLocked,
                onToggleHideEmpty: {
                    store.toggleHideEmptySampleHistory()
                    selectionHapticTrigger &+= 1
                },
                onTapCleanupEmpty: {
                    showingCleanupEmptyDialog = true
                },
                onTapBlindCupping: {
                    selectionHapticTrigger &+= 1
                    showingBlindCuppingLab = true
                }
            )
            .hoyiTypeBoundary()

            HistorySearchAndFilterStrip(
                criteria: $filterCriteria,
                beanOptions: beanOptions,
                curveOptions: curveOptions,
                photoWallpaper: isPhotoWallpaper,
                compactSpacing: decision.compactHome,
                resolveFallbackBeanName: { beanId in
                    let custom = store.beanMetadataSnapshot.beans[beanId]?.displayName
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return (custom?.isEmpty == false) ? custom : nil
                },
                resolveFallbackCurveName: { curveId in
                    store.factoryCurveCatalog?.curve(id: curveId)?.name
                        ?? store.allCurveLibraryItems.first(where: { $0.id == curveId })?.name
                },
                onFilterMutated: {
                    selectionHapticTrigger &+= 1
                }
            )
            .hoyiTypeBoundary()

            if filterCriteria.isActive && summary.totalMatched > 0 {
                HistoryFilterSummaryStrip(
                    summary: summary,
                    photoWallpaper: isPhotoWallpaper
                )
                .hoyiTypeBoundary()
            }

            if baseEntries.isEmpty {
                filteredEmptyCard.hoyiTypeBoundary()
            } else if entriesToDisplay.isEmpty {
                HistorySearchEmptyCard(
                    photoWallpaper: isPhotoWallpaper,
                    onClearFilters: {
                        filterCriteria = ShotHistoryFilterCriteria()
                        selectionHapticTrigger &+= 1
                    }
                )
                .hoyiTypeBoundary()
            } else if decision.twoPaneAllowed {
                ScrollView {
                    historyRows(entriesToDisplay)
                }
                .id(historyListThemeIdentity)
            } else {
                historyRows(entriesToDisplay)
            }
        }
    }

    private var filteredEmptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(theme.muted)
            Text(strings.bi("当前空记录已全部隐藏", "All empty records are hidden"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.center)
            Text(strings.bi(
                "已隐藏 \(store.hiddenEmptyHistoryCount) 条无采样点记录，可一键显示全部或清理空记录。",
                "\(store.hiddenEmptyHistoryCount) empty records are hidden. Show all or clean them up above."
            ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .multilineTextAlignment(.center)
            Button {
                store.setHideEmptySampleHistory(false)
                selectionHapticTrigger &+= 1
            } label: {
                Text(strings.bi("显示全部记录", "Show all records"))
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 16)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .capsule))
            .accessibilityIdentifier("history_show_all_empty_button")
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
    }

    private func historyRows(_ entries: [ShotHistoryEntry]) -> some View {
        LazyVStack(spacing: 8) {
            ForEach(entries, id: \.id) { entry in
                let isSelected = decision.twoPaneAllowed && selectedEntry?.id == entry.id
                let curveName = resolvedCurveName(for: entry)
                let notes = store.brewJournalEntries[entry.id]?.notes
                let canDeleteRow = !store.isNavigationLocked
                    && entry.id != store.activeShotId
                    && !entry.status.isUnsettled

                Button {
                    store.selectedHistoryId = entry.id
                    if !decision.twoPaneAllowed {
                        showingNarrowDetail = true
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(curveName)
                                .hoyiTypography(.action, weightOverride: isSelected ? 700 : 500)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if let mediaRec = store.mediaRecord(forShotId: entry.id) {
                                Image(systemName: mediaRec.transferState == .ready ? "video.fill" : "arrow.down.circle")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(mediaRec.transferState == .ready ? theme.pressure : theme.preheatAmber)
                                    .fixedSize()
                            }
                            if let rating = notes?.rating, rating > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(theme.preheatAmber)
                                    Text(verbatim: "\(rating)")
                                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                        .foregroundStyle(theme.muted)
                                        .monospacedDigit()
                                }
                                .fixedSize()
                            }
                            if !decision.twoPaneAllowed {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(theme.muted)
                            }
                        }

                        HStack(spacing: 8) {
                            Text(formattedCompactTimestamp(entry.startedAtMs))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            if let elapsed = entry.elapsedMs {
                                Text(String(format: "%.1fs", Double(elapsed) / 1_000.0))
                                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                    .foregroundStyle(theme.ink)
                                    .monospacedDigit()
                                    .fixedSize()
                            }

                            if let weight = entry.weightHundredthsGram {
                                Text(String(format: "%.1f g", Double(weight) / 100.0))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .foregroundStyle(theme.weight)
                                    .monospacedDigit()
                                    .fixedSize()
                            }

                            Spacer(minLength: 4)
                            compactStatusPill(for: entry.status)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .hoyiSurface(isSelected ? .selectedCard : .card, photoWallpaper: isPhotoWallpaper)
                }
                .buttonStyle(.hoyiRow(cornerRadius: theme.cardRadius))
                .contextMenu {
                    Button(role: .destructive) {
                        guard !store.isNavigationLocked else { return }
                        pendingDeleteEntry = entry
                    } label: {
                        Label(strings("history_action_delete_shot"), systemImage: "trash")
                    }
                    .disabled(!canDeleteRow)
                }
                .accessibilityIdentifier("history_row_\(entry.id)")
            }
        }
        .id(historyListThemeIdentity)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let entry = selectedEntry {
            let curveName = resolvedCurveName(for: entry)
            let notes = store.brewJournalEntries[entry.id]?.notes
            let currentSamples = loadedShotId == entry.id ? loadedSamples : []
            let hasLeverOpening = currentSamples.contains { $0.leverOpeningPercent != nil }
            let physicsAnalysis = ShotPhysicsDiagnostics.analyze(
                points: currentSamples,
                curve: store.physicsCurveReference(for: entry.curveId)
            )
            let physicsCardModel = ShotPhysicsSummaryCardModel.build(
                analysis: physicsAnalysis,
                localeIsZh: store.language == .chinese
            )
            let isPinnedAsGhost = store.pinnedGhostShotId == entry.id

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: decision.compactLandscapeExtraction ? 12 : 16) {
                    // Header with single localized status pill (de-duplicated)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(curveName)
                                    .hoyiTypography(decision.compactLandscapeExtraction ? .section : .title, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(2)
                                if ShotHistoryCleanupPolicy.isLeverShot(slot: entry.slot, hasLeverOpening: hasLeverOpening) {
                                    Text(strings("chart_series_lever_short"))
                                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                        .foregroundStyle(theme.surface)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule(style: .continuous).fill(theme.ink))
                                }
                            }
                            Text(formattedFullTimestamp(entry.startedAtMs))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 8)
                        localizedStatusPill(for: entry.status)
                    }

                    // Mandatory distinction warning when outcome is UNKNOWN
                    if entry.status == .unknown {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(theme.preheatAmber)
                            Text(strings("history_unknown_warning"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius)
                    }

                    // Focused KPI tiles (duration + yield + optional dose, zero status duplication)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                        statTile(
                            label: strings("history_duration"),
                            value: entry.elapsedMs.map { String(format: "%.1f s", Double($0) / 1_000.0) } ?? "—",
                            accent: theme.ink
                        )
                        statTile(
                            label: strings("history_end_scale"),
                            value: entry.weightHundredthsGram.map { String(format: "%.1f g", Double($0) / 100.0) } ?? "—",
                            accent: theme.weight
                        )
                        if let doseMg = notes?.doseMg {
                            statTile(
                                label: strings("journal_dose"),
                                value: "\(BeanQuantity.formatGrams(doseMg)) g",
                                accent: theme.coffee
                            )
                        }
                    }

                    let mediaRecord = store.mediaRecord(forShotId: entry.id)
                    let mediaVideoURL = mediaRecord != nil ? store.shotVideoFileURL(forShotId: entry.id) : nil
                    let isVideoCalibratedReady = mediaRecord?.transferState == .ready
                        && mediaRecord?.calibrationState == .calibrated
                        && mediaVideoURL != nil
                    let combinedVideoMoments = cachedMomentsShotId == entry.id ? cachedCombinedVideoMoments : []
                    let canOpenKeyframeSheet = keyframeLightboxShotId == entry.id && availableKeyframeLightboxItem != nil

                    if let mediaRecord {
                        ShotVideoPlaybackPanelView(
                            store: store,
                            shotId: entry.id,
                            record: mediaRecord,
                            videoURL: mediaVideoURL,
                            samples: currentSamples,
                            shotDurationMs: entry.elapsedMs ?? (currentSamples.map(\.elapsedMs).max() ?? 0),
                            compactLandscape: decision.compactLandscapeExtraction,
                            photoWallpaper: isPhotoWallpaper,
                            scrubSeekRequest: chartScrubSeekRequest,
                            reviewMoments: combinedVideoMoments,
                            externalSeekRequest: externalVideoSeekRequest,
                            onOpenKeyframeLightbox: canOpenKeyframeSheet
                                ? {
                                    if let item = availableKeyframeLightboxItem {
                                        activeKeyframeLightboxItem = item
                                    }
                                }
                                : nil,
                            onPlaybackElapsedMsChanged: { elapsedMs in
                                videoCursorElapsedMs = elapsedMs
                            }
                        )
                        .id("history_shot_video_anchor")
                    }

                    if !currentSamples.isEmpty {
                        HistoryChartModeSwitchStrip(
                            mode: $chartDisplayMode,
                            photoWallpaper: isPhotoWallpaper,
                            onSelected: {
                                selectionHapticTrigger &+= 1
                            }
                        )
                        .hoyiTypeBoundary()
                    }

                    let scrubCallback = makeChartScrubCallback(hasMedia: mediaRecord != nil)
                    if !currentSamples.isEmpty && chartDisplayMode == .phasePortrait {
                        let portrait = ShotPhasePortraitProjection.build(
                            points: currentSamples,
                            analysis: physicsAnalysis,
                            stageMarkers: loadedShotId == entry.id ? loadedStageMarkers : []
                        )
                        ShotPhasePortraitCanvasView(
                            projection: portrait,
                            height: decision.compactLandscapeExtraction ? 182 : 240,
                            photoWallpaper: isPhotoWallpaper,
                            externalCursorElapsedMs: mediaRecord != nil ? videoCursorElapsedMs : nil,
                            onScrubElapsedMsChanged: scrubCallback,
                            accessibilityContainerId: "history_pq_canvas_card"
                        )
                        .hoyiTypeBoundary()
                    } else {
                        // Unified 6+1 saved TSV sample curve replay (`曲线 N/6` / `N/7` + `#378` static zero-phase smoother + stage cut markers)
                        LiveExtractionCanvasChart(
                            points: currentSamples,
                            axisMode: decision.compactHome ? decision.fullWidthChartAxisMode : decision.chartAxisMode,
                            seriesSelection: store.chartSeriesSelection,
                            smoothingPolicy: store.chartDisplaySmoother,
                            leverAvailable: hasLeverOpening,
                            liveLeverOpeningPercent: nil,
                            stageMarkers: loadedShotId == entry.id ? loadedStageMarkers : [],
                            isLiveMode: false,
                            height: decision.compactLandscapeExtraction ? 182 : 240,
                            photoWallpaper: isPhotoWallpaper,
                            physicsOverlay: showPhysicsOverlayOnMainChart ? physicsCardModel.overlay : nil,
                            externalCursorElapsedMs: mediaRecord != nil ? videoCursorElapsedMs : nil,
                            onScrubElapsedMsChanged: scrubCallback,
                            onToggleMetric: { metric in
                                Task { await store.toggleChartSeriesMetric(metric) }
                            }
                        )
                        .hoyiTypeBoundary()
                    }

                    // Subtle sample count metadata strip (preserves `history_sample_count_value` UITest ID)
                    HStack(spacing: 4) {
                        Text(strings.bi("采样点", "Samples"))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Text(loadedShotId == entry.id ? "\(loadedSamples.count)" : "…")
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .monospacedDigit()
                            .accessibilityIdentifier("history_sample_count_value")
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)

                    // Persistent scale / net beverage provenance notice (preserves UITest ID)
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "scalemass")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.muted)
                            .padding(.top, 2)
                        Text(scaleWeightDisclaimerText(for: currentSamples))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history_scale_disclaimer_banner")

                    if let reason = entry.reason, !reason.isEmpty {
                        let displayReason = BrewFeedbackCompletion.stopReasonLabel(
                            rawReason: reason,
                            language: store.language
                        ) ?? reason
                        HoyiInlineFooterNote(text: displayReason)
                    }

                    if entry.status == .ended {
                        HStack(spacing: 10) {
                            Button {
                                showingComparison = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chart.xyaxis.line")
                                        .font(.system(size: 14, weight: .medium))
                                    Text(strings("journal_compare"))
                                        .hoyiTypography(.action, weightOverride: 500)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                            .accessibilityIdentifier("history_compare_button")

                            Button {
                                showingShareWorkbench = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.up")
                                        .font(.system(size: 14, weight: .medium))
                                    Text(strings.bi("海报 / CSV", "Poster / CSV"))
                                        .hoyiTypography(.action, weightOverride: 700)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                            .accessibilityIdentifier("history_share_button")
                        }
                    }

                    if !currentSamples.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                selectionHapticTrigger &+= 1
                                Task {
                                    if isPinnedAsGhost {
                                        await store.unpinGhostShot()
                                    } else {
                                        await store.pinGhostShot(id: entry.id)
                                    }
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: isPinnedAsGhost ? "pin.fill" : "pin")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(strings.bi(
                                        isPinnedAsGhost ? "已钉选 Ghost" : "钉选 Ghost",
                                        isPinnedAsGhost ? "Ghost Pinned" : "Pin Ghost"
                                    ))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                }
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(
                                isPinnedAsGhost
                                    ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                                    : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                            )
                            .accessibilityAddTraits(isPinnedAsGhost ? [.isSelected] : [])
                            .accessibilityIdentifier("history_pin_ghost_button")

                            Button {
                                selectionHapticTrigger &+= 1
                                showingCloneSheet = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "slider.horizontal.3")
                                        .font(.system(size: 13, weight: .semibold))
                                    Text(strings.bi("克隆为高级曲线", "Clone to Curve"))
                                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                            .accessibilityIdentifier("history_clone_to_advanced_button")
                        }
                        .hoyiTypeBoundary()

                        if let consistencyReport = (loadedConsistencyShotId == entry.id ? loadedConsistencyReport : nil) {
                            ShotConsistencyCardView(
                                report: consistencyReport,
                                photoWallpaper: isPhotoWallpaper,
                                compactLandscape: decision.compactLandscapeExtraction,
                                accessibilityContainerId: "history_consistency_card"
                            )
                            .hoyiTypeBoundary()
                        }

                        ShotPhysicsDiagnosticsCardView(
                            model: physicsCardModel,
                            photoWallpaper: isPhotoWallpaper,
                            overlayOnMainChart: $showPhysicsOverlayOnMainChart,
                            compactLandscape: decision.compactLandscapeExtraction
                        )
                        .hoyiTypeBoundary()
                    }

                    HoyiHairlineDivider()

                    let associatedReports = store.associatedAiReports(forShotId: entry.id)
                    let savedReports = store.aiAnalysisReports(forShotId: entry.id)
                    let hasPerShotSession = store.hasPerShotAiSession(shotId: entry.id)
                    let autoReviewMoments = (cachedMomentsShotId == entry.id) ? cachedAutoReviewMoments : []

                    if hasPerShotSession {
                        Button {
                            selectionHapticTrigger &+= 1
                            store.openPerShotAiSession(shotId: entry.id, autoPromptIfEmpty: false)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bubble.left.and.text.bubble.right.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                Text(strings.bi("继续本杯 AI 复盘", "Continue Shot AI Review"))
                                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.84)
                            }
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                        .accessibilityIdentifier("history_continue_per_shot_ai_button")
                        .hoyiTypeBoundary()
                    }

                    AiAutoShotReviewCardView(
                        shotId: entry.id,
                        reviewResult: store.shotReviewResult(for: entry.id),
                        activeProfileName: store.aiCoordinator?.effectiveShotReviewProfile.name,
                        isMockMode: store.isAiMockMode,
                        photoWallpaper: isPhotoWallpaper,
                        hasShareableReport: !associatedReports.isEmpty,
                        hasShotVideo: mediaRecord?.transferState == .ready
                            && mediaVideoURL != nil,
                        activeModelSupportsVision: store.aiCoordinator?.activeModelSupportsVision ?? true,
                        isVisualAutoReviewAuthorized: (store.aiCoordinator?.effectiveShotReviewSupportsVision == true)
                            && (store.aiCoordinator?.isVisualAutoShotReviewAuthorized == true),
                        autoAttachVideoInDeepReview: store.shotCaptureCoordinator?.autoAttachShotVideoInDeepReview ?? true,
                        onOpenDeepAnalysis: {
                            if store.hasPerShotAiSession(shotId: entry.id) {
                                store.openPerShotAiSession(shotId: entry.id, autoPromptIfEmpty: false)
                            } else {
                                store.openAiDeepAnalysis(forShotId: entry.id)
                            }
                        },
                        onShareReport: {
                            presentAiReportShare(for: entry, reports: associatedReports, preferredReportId: nil)
                        }
                    )
                    .hoyiTypeBoundary()

                    if isVideoCalibratedReady,
                       let mediaRecord,
                       let mediaVideoURL,
                       !autoReviewMoments.isEmpty {
                        HistoryAutoReviewEvidenceStripCard(
                            moments: autoReviewMoments,
                            mediaRecord: mediaRecord,
                            videoURL: mediaVideoURL,
                            isChinese: store.language == .chinese,
                            photoWallpaper: isPhotoWallpaper,
                            onSelectMoment: { moment in
                                jumpToVideoMoment(moment, scrollProxy: scrollProxy)
                            }
                        )
                        .hoyiTypeBoundary()
                    }

                    if !savedReports.isEmpty {
                        savedAiReportsCard(
                            for: entry,
                            savedReports: savedReports,
                            associatedReports: associatedReports,
                            mediaRecord: isVideoCalibratedReady ? mediaRecord : nil,
                            videoURL: isVideoCalibratedReady ? mediaVideoURL : nil,
                            onSelectMoment: { moment in
                                jumpToVideoMoment(moment, scrollProxy: scrollProxy)
                            }
                        )
                        .hoyiTypeBoundary()
                    }

                    inlineBrewJournalCard(for: entry).hoyiTypeBoundary()

                    Button(role: .destructive) {
                        guard !store.isNavigationLocked else { return }
                        pendingDeleteEntry = entry
                    } label: {
                        Text(strings("history_action_delete_shot"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                    .disabled(store.isNavigationLocked || entry.id == store.activeShotId || entry.status.isUnsettled)
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                    .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
                }
            }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.system(size: 32, weight: .regular))
                    .foregroundStyle(theme.muted)
                Text(strings.bi("暂无可展示记录", "No records selected"))
                    .hoyiTypography(.section, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(filterCriteria.isActive && !store.visibleHistoryEntries.isEmpty
                    ? strings.bi(
                        "当前筛选条件暂无匹配记录，可在左侧调整或清除筛选。",
                        "No records match your active search or filters. Adjust or clear filters on the left."
                    )
                    : strings.bi(
                        "可点击左侧「显示全部记录」查看隐藏的空记录，或点击「清理空记录」批量清理。",
                        "Tap “Show all records” on the left to inspect hidden empty shots, or clean them up."
                    ))
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.muted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Saved / Synced AI Analysis Reports (Keyless Peer Readable & Shareable)

    private func presentAiReportShare(
        for entry: ShotHistoryEntry,
        reports: [AiAssociatedReportItem],
        preferredReportId: String?
    ) {
        let primary = preferredReportId.flatMap { id in reports.first(where: { $0.id == id }) } ?? reports.first
        let fallbackTitle = strings.bi("AI 单杯分析报告", "AI Shot Analysis Report")
        aiReportSharePayload = AiReportShareSheetPayload(
            id: primary?.id ?? "shot-report-\(entry.id)",
            title: primary?.title ?? fallbackTitle,
            markdownBody: primary?.markdownBody ?? "",
            createdAtMs: primary?.createdAtMs ?? entry.startedAtMs,
            modelName: primary?.modelLabel ?? store.resolvedActiveAiModelLabel(),
            initialShotId: entry.id,
            associatedReports: reports,
            initialSelectedReportId: primary?.id
        )
    }

    private func savedAiReportsCard(
        for entry: ShotHistoryEntry,
        savedReports: [AiAnalysisReport],
        associatedReports: [AiAssociatedReportItem],
        mediaRecord: ShotMediaRecord?,
        videoURL: URL?,
        onSelectMoment: @escaping (ShotReviewVideoMoment) -> Void
    ) -> some View {
        let isChinese = (store.language == .chinese)
        let momentsByReportId = (cachedMomentsShotId == entry.id) ? cachedSavedReportMoments : [:]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text(strings.bi("已保存的 AI 分析报告", "Saved AI Analysis Reports"))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                Text(verbatim: "\(savedReports.count)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            VStack(spacing: 10) {
                ForEach(savedReports.prefix(5)) { report in
                    let isExpanded = expandedSavedReportIds.contains(report.id)
                    let reportMoments = momentsByReportId[report.id] ?? []
                    HistorySavedAiReportCard(
                        report: report,
                        modelLabel: store.friendlyAiModelLabel(for: report.modelId),
                        dateText: formatSavedReportDate(report.updatedAtMs),
                        isExpanded: isExpanded,
                        isChinese: isChinese,
                        photoWallpaper: isPhotoWallpaper,
                        mediaRecord: mediaRecord,
                        videoURL: videoURL,
                        moments: reportMoments,
                        onToggleExpand: {
                            selectionHapticTrigger &+= 1
                            withAnimation(HoyiMotion.quickFade) {
                                if expandedSavedReportIds.contains(report.id) {
                                    expandedSavedReportIds.remove(report.id)
                                } else {
                                    expandedSavedReportIds.insert(report.id)
                                }
                            }
                        },
                        onContinueChat: {
                            selectionHapticTrigger &+= 1
                            store.openPerShotAiSession(shotId: entry.id, autoPromptIfEmpty: false)
                        },
                        onExportPoster: {
                            selectionHapticTrigger &+= 1
                            presentAiReportShare(
                                for: entry,
                                reports: associatedReports,
                                preferredReportId: report.id
                            )
                        },
                        onSelectMoment: onSelectMoment,
                        onRequestOpenExternalURL: { url in
                            pendingExternalMarkdownURL = url
                        }
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private func formatSavedReportDate(_ epochMs: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(max(0, epochMs)) / 1_000.0))
    }

    // MARK: - Inline BrewJournal Tasting Review

    private func inlineBrewJournalCard(for entry: ShotHistoryEntry) -> some View {
        let journal = store.brewJournalEntries[entry.id]
        let notes = journal?.notes

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(strings("history_preview_personal_review"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer()
                if let rating = reviewRating, rating == 2 || rating == 4 {
                    Text(strings.bi("已同步评分 \(rating)/5", "Synced \(rating)/5"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.selected))
                }
            }

            if let beanName = notes?.beanName, !beanName.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(beanName)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        if let doseMg = notes?.doseMg {
                            Text("\(strings("journal_dose")) \(BeanQuantity.formatGrams(doseMg)) g")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                    }
                    Spacer(minLength: 4)
                    if notes?.doseMg != nil {
                        Button {
                            pendingRevertEntry = entry
                        } label: {
                            Text(strings("completion_card_bean_revert"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
                        .accessibilityIdentifier("history_revert_bean_button")
                    }
                }
                .padding(10)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
            }

            if let reviewStatusMessage {
                Text(reviewStatusMessage)
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(reviewStatusIsError ? theme.alarm : theme.success)
            }

            // 3-tier quick rating (1 / 3 / 5) while preserving synced 2 / 4 ratings unchanged.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings("review_rating_label"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    if reviewRating != nil {
                        Button(strings("bean_v3_rating_clear")) {
                            reviewRating = nil
                        }
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.primary)
                        .frame(minWidth: 48, minHeight: 48)
                    }
                }
                HStack(spacing: 8) {
                    ratingTierButton(score: 1, title: strings("review_rating_bad"))
                    ratingTierButton(score: 3, title: strings("review_rating_ok"))
                    ratingTierButton(score: 5, title: strings("review_rating_good"))
                }
            }

            // 7 quick flavor chips (multi-select toggle)
            VStack(alignment: .leading, spacing: 6) {
                Text(strings("review_quick_tags_label"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(Self.quickFlavorTagKeys, id: \.self) { tagKey in
                        let label = strings(tagKey)
                        let selected = tasteContainsToken(label)
                        Button {
                            toggleFlavorTag(label)
                            selectionHapticTrigger &+= 1
                        } label: {
                            Text(label)
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(selected ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    }
                }
            }

            reviewField(label: strings("journal_grind"), placeholder: strings("journal_grind_hint"), text: $reviewGrind)
            reviewField(label: strings("journal_taste"), placeholder: strings("journal_taste_hint"), text: $reviewTaste)
            reviewField(label: strings("journal_next"), placeholder: strings("journal_next_hint"), text: $reviewNextAdjustment)

            Button {
                showExpectationField.toggle()
            } label: {
                Text(showExpectationField
                    ? strings("review_expectation_toggle_hide")
                    : strings("review_expectation_toggle_show"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiChrome(scaleOnPress: false))

            if showExpectationField {
                reviewField(label: strings("journal_expectation"), placeholder: strings("journal_expectation_hint"), text: $reviewExpectation)
            }

            Button {
                Task { await saveBrewJournalReview(for: entry) }
            } label: {
                Text(strings("journal_save"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.primaryActionRadius)))
            .disabled(isSavingReview)
        }
        .padding(12)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func ratingTierButton(score: Int, title: String) -> some View {
        let selected = reviewRating == score
        return Button {
            reviewRating = score
            selectionHapticTrigger &+= 1
        } label: {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(selected
            ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
            : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
    }

    private func reviewField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        }
    }

    // MARK: - Helpers

    private func resolvedCurveName(for entry: ShotHistoryEntry) -> String {
        store.factoryCurveCatalog?.curve(id: entry.curveId)?.name
            ?? store.allCurveLibraryItems.first(where: { $0.id == entry.curveId })?.name
            ?? entry.curveId
    }

    private func filterItem(for entry: ShotHistoryEntry) -> ShotHistoryFilterItem {
        let notes = store.brewJournalEntries[entry.id]?.notes
        let rawBeanId = notes?.beanId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let beanId = (rawBeanId?.isEmpty == false) ? notes?.beanId : nil
        let beanMeta = beanId.flatMap { store.beanMetadataSnapshot.beans[$0] }

        let customBeanName = beanMeta?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let journalBeanName = notes?.beanName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let beanName = (customBeanName?.isEmpty == false ? customBeanName : nil)
            ?? (journalBeanName?.isEmpty == false ? journalBeanName : nil)

        let rawRoaster = beanMeta?.roaster.trimmingCharacters(in: .whitespacesAndNewlines)
        let roaster = (rawRoaster?.isEmpty == false) ? rawRoaster : nil

        let notesText: String = {
            guard let notes else { return "" }
            return [notes.grind, notes.taste, notes.nextAdjustment, notes.curveExpectation]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }()

        let review = store.shotReviewResult(for: entry.id)
        let hasAiReview = review?.status == .ready
            && !(review?.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)

        return ShotHistoryFilterItem(
            id: entry.id,
            curveId: entry.curveId,
            curveName: resolvedCurveName(for: entry),
            beanId: beanId,
            beanName: beanName,
            roaster: roaster,
            notesText: notesText,
            rating: notes?.rating,
            hasAiReview: hasAiReview,
            status: entry.status,
            elapsedMs: entry.elapsedMs,
            yieldGrams: nil,
            rawScaleGrams: entry.weightHundredthsGram.map { Double($0) / 100.0 }
        )
    }

    private func tasteSeparator() -> String {
        store.language == .chinese ? "、" : ", "
    }

    private func tasteContainsToken(_ token: String) -> Bool {
        let separators = CharacterSet(charactersIn: "、,，;；")
        let tokens = reviewTaste
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return tokens.contains(token)
    }

    private func toggleFlavorTag(_ tag: String) {
        let separators = CharacterSet(charactersIn: "、,，;；")
        var tokens = reviewTaste
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if let idx = tokens.firstIndex(of: tag) {
            tokens.remove(at: idx)
        } else {
            tokens.append(tag)
        }
        reviewTaste = tokens.joined(separator: tasteSeparator())
    }

    private func suggestedComparisonPartner(for entry: ShotHistoryEntry) -> ShotHistoryEntry? {
        let filteredCandidates = displayedHistoryEntries
        if let sameCurve = filteredCandidates.first(where: { $0.id != entry.id && $0.curveId == entry.curveId }) {
            return sameCurve
        }
        if let anyFiltered = filteredCandidates.first(where: { $0.id != entry.id }) {
            return anyFiltered
        }
        let allVisible = store.visibleHistoryEntries
        if let sameCurve = allVisible.first(where: { $0.id != entry.id && $0.curveId == entry.curveId }) {
            return sameCurve
        }
        return allVisible.first(where: { $0.id != entry.id })
    }

    private func syncReviewDraftIfNeeded(force: Bool) {
        guard let entry = selectedEntry else {
            loadedJournalShotId = nil
            return
        }
        guard force || loadedJournalShotId != entry.id else { return }
        loadedJournalShotId = entry.id
        let notes = store.brewJournalEntries[entry.id]?.notes ?? BrewJournalNotes()
        reviewGrind = notes.grind
        reviewExpectation = notes.curveExpectation
        reviewTaste = notes.taste
        reviewNextAdjustment = notes.nextAdjustment
        reviewRating = notes.rating
        showExpectationField = !notes.curveExpectation.isEmpty
        reviewStatusMessage = nil
        reviewStatusIsError = false
    }

    private func saveBrewJournalReview(for entry: ShotHistoryEntry) async {
        guard loadedJournalShotId == entry.id else { return }
        isSavingReview = true
        defer { isSavingReview = false }
        let captured = (
            grind: reviewGrind,
            expectation: reviewExpectation,
            taste: reviewTaste,
            next: reviewNextAdjustment,
            rating: reviewRating
        )
        do {
            if store.brewJournalEntries[entry.id] == nil, let journalStore = store.brewJournalStore {
                let obs = BrewJournalObservation(
                    id: entry.id,
                    curveId: entry.curveId,
                    startedAtMs: entry.startedAtMs,
                    endedAtMs: entry.endedAtMs,
                    elapsedMs: entry.elapsedMs,
                    status: entry.status,
                    reason: entry.reason,
                    weightHundredthsGram: entry.weightHundredthsGram
                )
                try await journalStore.observe(obs)
            }
            try await store.updateBrewJournalNotes(shotId: entry.id) { notes in
                notes.grind = captured.grind
                notes.curveExpectation = captured.expectation
                notes.taste = captured.taste
                notes.nextAdjustment = captured.next
                notes.rating = captured.rating
            }
            reviewStatusMessage = strings.bi("已保存冲煮笔记", "Brew notes saved")
            reviewStatusIsError = false
            saveHapticTrigger &+= 1
        } catch {
            reviewStatusMessage = error.localizedDescription
            reviewStatusIsError = true
        }
    }

    private func performRevertBeanShot(entry: ShotHistoryEntry) async {
        do {
            let outcome = try await store.revertSettledBeanShot(
                shotId: entry.id,
                reason: strings("dose_revert_ledger_reason")
            )
            switch outcome {
            case .reverted:
                reviewStatusMessage = strings("history_revert_bean_done")
                reviewStatusIsError = false
            case .alreadyReverted:
                reviewStatusMessage = strings("history_revert_bean_already")
                reviewStatusIsError = false
            case .notEligible:
                reviewStatusMessage = strings("history_revert_bean_failed")
                reviewStatusIsError = true
            }
        } catch {
            reviewStatusMessage = error.localizedDescription
            reviewStatusIsError = true
        }
    }

    private func localizedStatusPill(for status: ShotStatus) -> some View {
        let (text, tint): (String, Color) = {
            switch status {
            case .starting:
                return (strings.bi("启动中", "Starting"), theme.primary)
            case .running:
                return (strings("task_shell_machine_extraction"), theme.primary)
            case .stopRequested:
                return (strings.bi("停止中", "Stopping"), theme.preheatAmber)
            case .unknown:
                return (strings.bi("结果未知", "Unknown"), theme.preheatAmber)
            case .ended:
                return (strings("history_status_ended"), theme.success)
            case .notStarted:
                return (strings("history_status_not_started"), theme.muted)
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(text)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(tint)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.20 : 0.12)))
    }

    private func compactStatusPill(for status: ShotStatus) -> some View {
        let (text, tint): (String, Color) = {
            switch status {
            case .starting:
                return (strings.bi("启动中", "Starting"), theme.primary)
            case .running:
                return (strings("task_shell_machine_extraction"), theme.primary)
            case .stopRequested:
                return (strings.bi("停止中", "Stopping"), theme.preheatAmber)
            case .unknown:
                return (strings.bi("未知", "Unknown"), theme.preheatAmber)
            case .ended:
                return (strings.bi("已结束", "Ended"), theme.success)
            case .notStarted:
                return (strings("history_status_not_started"), theme.muted)
            }
        }()

        return Text(text)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .fixedSize()
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule(style: .continuous).fill(tint.opacity(theme.isDark ? 0.20 : 0.12)))
    }

    private func statTile(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(value)
                .hoyiNumericReadout(.section, weightOverride: 700)
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func formattedCompactTimestamp(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1_000.0))
    }

    private func formattedFullTimestamp(_ ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1_000.0)
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: store.language.rawValue)
        return formatter.string(from: date)
    }

    private func scaleWeightDisclaimerText(for samples: [ShotPoint]) -> String {
        let hasConfirmed = samples.contains { $0.beverageHundredthsGram != nil && $0.beverageSource == .confirmed }
        let hasEstimated = samples.contains { $0.beverageHundredthsGram != nil && $0.beverageSource == .estimated }
        if hasConfirmed && hasEstimated {
            return strings.bi(
                "净液重包含去皮段与估算段，分段处不连线；原始秤读数另行保留。",
                "Includes tare-confirmed and estimated net yield segments (unlinked across breaks); raw scale readings are kept separately."
            )
        } else if hasConfirmed {
            return strings.bi(
                "出液净重已去皮确认，原始秤读数另行保留。",
                "Net beverage weight confirmed after tare; raw scale readings are kept separately."
            )
        } else if hasEstimated {
            return strings.bi(
                "出液净重按 2 秒后基线估算，仅供参考；原始秤读数另行保留。",
                "Net beverage weight estimated from the post-2s baseline for reference; raw scale readings are kept separately."
            )
        } else {
            return strings("history_scale_disclaimer")
        }
    }

    private func makeChartScrubCallback(hasMedia: Bool) -> ((Int64?) -> Void)? {
        guard hasMedia else { return nil }
        return { elapsedMs in
            if let elapsedMs {
                videoCursorElapsedMs = nil
                chartScrubSeekCounter &+= 1
                chartScrubSeekRequest = ShotVideoScrubSeekRequest(
                    id: chartScrubSeekCounter,
                    elapsedMs: elapsedMs
                )
            } else {
                videoCursorElapsedMs = nil
            }
        }
    }

    private func jumpToVideoMoment(
        _ moment: ShotReviewVideoMoment,
        scrollProxy: ScrollViewProxy
    ) {
        selectionHapticTrigger &+= 1
        videoCursorElapsedMs = moment.shotElapsedMs
        externalVideoSeekRequest = ShotVideoSeekCommand(
            shotElapsedMs: moment.shotElapsedMs,
            playbackRate: 0.5
        )
        withAnimation(.easeInOut(duration: 0.25)) {
            scrollProxy.scrollTo("history_shot_video_anchor", anchor: .top)
        }
    }

    private func recomputeVideoMomentsCache() {
        guard let entry = selectedEntry,
              let mediaRecord = store.mediaRecord(forShotId: entry.id),
              mediaRecord.transferState == .ready,
              mediaRecord.calibrationState == .calibrated,
              store.shotVideoFileURL(forShotId: entry.id) != nil else {
            cachedCombinedVideoMoments = []
            cachedAutoReviewMoments = []
            cachedSavedReportMoments = [:]
            cachedMomentsShotId = selectedEntry?.id
            return
        }

        let currentSamples = loadedShotId == entry.id ? loadedSamples : []
        let currentMarkers = loadedShotId == entry.id ? loadedStageMarkers : []
        let shotDurationMs = entry.elapsedMs ?? (currentSamples.map(\.elapsedMs).max() ?? 0)
        let physicsSummary: ShotPhysicsSummary? = currentSamples.isEmpty
            ? nil
            : ShotPhysicsDiagnostics.analyze(
                points: currentSamples,
                curve: store.physicsCurveReference(for: entry.curveId)
            ).summary
        let isChinese = (store.language == .chinese)
        let savedReports = Array(store.aiAnalysisReports(forShotId: entry.id).prefix(5))
        let autoReviewResult = store.shotReviewResult(for: entry.id)
        let autoReviewText: String? = (autoReviewResult?.status == .ready)
            ? autoReviewResult?.text?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil

        var combinedTexts = savedReports.map(\.markdownBody)
        if let autoReviewText, !autoReviewText.isEmpty {
            combinedTexts.append(autoReviewText)
        }

        cachedCombinedVideoMoments = ShotReviewMomentExtractor.extractMoments(
            fromTexts: combinedTexts,
            shotDurationMs: shotDurationMs,
            clipDurationMs: mediaRecord.durationMs,
            effectiveVideoStartOffsetMs: mediaRecord.effectiveVideoStartOffsetMs,
            isTimelineCalibrated: true,
            physicsSummary: physicsSummary,
            stageMarkers: currentMarkers,
            maxCount: 6,
            isChinese: isChinese
        )

        if let autoReviewText, !autoReviewText.isEmpty {
            cachedAutoReviewMoments = ShotReviewMomentExtractor.extractMoments(
                fromTexts: [autoReviewText],
                shotDurationMs: shotDurationMs,
                clipDurationMs: mediaRecord.durationMs,
                effectiveVideoStartOffsetMs: mediaRecord.effectiveVideoStartOffsetMs,
                isTimelineCalibrated: true,
                physicsSummary: physicsSummary,
                stageMarkers: currentMarkers,
                maxCount: 4,
                isChinese: isChinese
            )
        } else {
            cachedAutoReviewMoments = []
        }

        var perReport: [String: [ShotReviewVideoMoment]] = [:]
        for report in savedReports {
            let moments = ShotReviewMomentExtractor.extractMoments(
                fromTexts: [report.markdownBody],
                shotDurationMs: shotDurationMs,
                clipDurationMs: mediaRecord.durationMs,
                effectiveVideoStartOffsetMs: mediaRecord.effectiveVideoStartOffsetMs,
                isTimelineCalibrated: true,
                physicsSummary: physicsSummary,
                stageMarkers: currentMarkers,
                maxCount: 6,
                isChinese: isChinese
            )
            if !moments.isEmpty {
                perReport[report.id] = moments
            }
        }
        cachedSavedReportMoments = perReport
        cachedMomentsShotId = entry.id
    }

    private func refreshAvailableKeyframeLightboxItem() {
        guard let entry = selectedEntry,
              let mediaRecord = store.mediaRecord(forShotId: entry.id),
              mediaRecord.transferState == .ready else {
            availableKeyframeLightboxItem = nil
            keyframeLightboxShotId = selectedEntry?.id
            return
        }
        availableKeyframeLightboxItem = store.loadLatestShotContactSheetLightboxItem(forShotId: entry.id)
        keyframeLightboxShotId = entry.id
    }

    private func loadSamplesForSelected() async {
        guard let entry = selectedEntry else {
            loadedSamples = []
            loadedStageMarkers = []
            loadedShotId = nil
            loadedConsistencyReport = nil
            loadedConsistencyShotId = nil
            return
        }
        let targetId = entry.id
        async let samplesTask = store.loadHistorySamples(id: targetId)
        async let markersTask = store.loadStageMarkers(forShotId: targetId)
        let (samples, markers) = await (samplesTask, markersTask)
        guard !Task.isCancelled, selectedEntry?.id == targetId else { return }
        loadedSamples = samples
        loadedStageMarkers = markers
        loadedShotId = targetId
        await recomputeConsistency(for: entry, samples: samples)
    }

    private func recomputeConsistency(for entry: ShotHistoryEntry, samples: [ShotPoint]) async {
        guard !samples.isEmpty else {
            loadedConsistencyReport = nil
            loadedConsistencyShotId = entry.id
            return
        }
        let report = await store.computeSingleShotConsistency(for: entry, samples: samples)
        guard !Task.isCancelled, selectedEntry?.id == entry.id else { return }
        loadedConsistencyReport = report
        loadedConsistencyShotId = entry.id
    }
}

/// Flat non-generic segmented capsule switcher for `时间轴` / `P–Q 相平面` (`>= 48pt` hit targets, 1 MB stack-safe).
private struct HistoryChartModeSwitchStrip: View {
    @Binding var mode: HistoryChartDisplayMode
    let photoWallpaper: Bool
    let onSelected: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 4) {
            segmentButton(
                target: .timeline,
                icon: "waveform.path.ecg",
                title: strings.bi("时间轴", "Timeline"),
                accessibilityId: "history_chart_mode_timeline"
            )
            segmentButton(
                target: .phasePortrait,
                icon: "point.topleft.down.to.point.bottomright.curvepath",
                title: strings.bi("P–Q 相平面", "P–Q Phase"),
                accessibilityId: "history_chart_mode_pq"
            )
        }
        .padding(4)
        .frame(maxWidth: .infinity)
        .background(
            Capsule(style: .continuous)
                .fill(photoWallpaper ? theme.innerCellFill.opacity(0.92) : theme.innerCellFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
                .allowsHitTesting(false)
        )
    }

    private func segmentButton(
        target: HistoryChartDisplayMode,
        icon: String,
        title: String,
        accessibilityId: String
    ) -> some View {
        let isSelected = (mode == target)
        return Button {
            guard mode != target else { return }
            mode = target
            onSelected()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                Text(title)
                    .hoyiTypography(.caption, weightOverride: isSelected ? 700 : 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(isSelected ? theme.onPrimary : theme.ink)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? theme.primary : Color.clear)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier(accessibilityId)
    }
}

/// Flat non-generic top filter, cleanup & Blind Cupping toolbar for `HistoryListAndDetailView` (1 MB stack-safe).
private struct HistoryToolbarStrip: View {
    let hideEmptySamples: Bool
    let hiddenEmptyCount: Int
    let cleanableEmptyCount: Int
    let isNavigationLocked: Bool
    let onToggleHideEmpty: () -> Void
    let onTapCleanupEmpty: () -> Void
    let onTapBlindCupping: () -> Void

    @Environment(\.hoyiStrings) private var strings

    private var toggleLabel: String {
        if hideEmptySamples {
            if hiddenEmptyCount > 0 {
                return strings.bi("显示全部（已藏 \(hiddenEmptyCount)）", "Show all (\(hiddenEmptyCount) hidden)")
            }
            return strings.bi("显示全部", "Show all")
        }
        return strings.bi("隐藏空记录", "Hide empty")
    }

    private var showCleanupButton: Bool {
        cleanableEmptyCount > 0 && !isNavigationLocked
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showCleanupButton {
                HStack(spacing: 8) {
                    toggleEmptyButton
                    cleanupEmptyButton
                }
                blindCuppingButton
            } else {
                HStack(spacing: 8) {
                    toggleEmptyButton
                    blindCuppingButton
                }
            }
        }
    }

    private var toggleEmptyButton: some View {
        Button(action: onToggleHideEmpty) {
            HStack(spacing: 5) {
                Image(systemName: hideEmptySamples ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .font(.system(size: 13, weight: .medium))
                Text(toggleLabel)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(hideEmptySamples ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
        .accessibilityIdentifier("history_filter_empty_toggle")
    }

    private var cleanupEmptyButton: some View {
        Button(action: onTapCleanupEmpty) {
            HStack(spacing: 5) {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                Text(strings.bi("清理空记录 (\(cleanableEmptyCount))", "Clean empty (\(cleanableEmptyCount))"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
        .accessibilityIdentifier("history_cleanup_empty_button")
    }

    private var blindCuppingButton: some View {
        Button(action: onTapBlindCupping) {
            HStack(spacing: 5) {
                Image(systemName: "flask.fill")
                    .font(.system(size: 13, weight: .semibold))
                Text(strings.bi("盲测实验台", "Blind Cupping"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiTinted(shape: .capsule))
        .accessibilityIdentifier("history_blind_cupping_button")
    }
}

private struct HistoryFacetOption: Identifiable, Equatable {
    let id: String
    let name: String
    let count: Int
}

/// Flat non-generic search input + horizontal filter pill strip for `HistoryListAndDetailView` (1 MB stack-safe).
private struct HistorySearchAndFilterStrip: View {
    @Binding var criteria: ShotHistoryFilterCriteria
    let beanOptions: [HistoryFacetOption]
    let curveOptions: [HistoryFacetOption]
    let photoWallpaper: Bool
    let compactSpacing: Bool
    let resolveFallbackBeanName: (String) -> String?
    let resolveFallbackCurveName: (String) -> String?
    let onFilterMutated: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var activeBeanLabel: String {
        guard let beanId = criteria.beanId, !beanId.isEmpty else {
            return strings.bi("豆子", "Bean")
        }
        if let option = beanOptions.first(where: { $0.id == beanId }) {
            return option.name
        }
        return resolveFallbackBeanName(beanId) ?? strings.bi("已选豆子", "Bean")
    }

    private var activeCurveLabel: String {
        guard let curveId = criteria.curveId, !curveId.isEmpty else {
            return strings.bi("曲线", "Curve")
        }
        if let option = curveOptions.first(where: { $0.id == curveId }) {
            return option.name
        }
        return resolveFallbackCurveName(curveId) ?? curveId
    }

    private func ratingShortLabel(_ rating: ShotRatingFilter) -> String {
        switch rating {
        case .all:
            return strings.bi("评分", "Rating")
        case .liked:
            return strings.bi("好评", "Liked")
        case .neutral:
            return strings.bi("一般", "Neutral")
        case .disliked:
            return strings.bi("不满意", "Disliked")
        case .unrated:
            return strings.bi("未评分", "Unrated")
        }
    }

    private func ratingMenuLabel(_ rating: ShotRatingFilter) -> String {
        switch rating {
        case .all:
            return strings.bi("全部评分", "All Ratings")
        case .liked:
            return strings.bi("好评 (5★)", "Liked (5★)")
        case .neutral:
            return strings.bi("一般 (3★)", "Neutral (3★)")
        case .disliked:
            return strings.bi("不满意 (1★)", "Disliked (1★)")
        case .unrated:
            return strings.bi("未评分", "Unrated")
        }
    }

    private func menuPillLabel(
        icon: String,
        title: String,
        isActive: Bool,
        maxTextWidth: CGFloat? = nil
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
            Text(title)
                .hoyiTypography(.caption, weightOverride: isActive ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .frame(maxWidth: maxTextWidth, alignment: .leading)
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .opacity(0.75)
        }
        .foregroundStyle(isActive ? theme.onPrimary : theme.ink)
        .padding(.horizontal, 12)
        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        .background(
            Capsule(style: .continuous)
                .fill(isActive ? theme.primary : theme.innerCellFill)
        )
        .contentShape(Capsule(style: .continuous))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compactSpacing ? 6 : 8) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.muted)
                TextField(
                    strings.bi("搜索曲线、豆子、烘焙商或笔记", "Search curves, beans, roasters, notes"),
                    text: $criteria.query
                )
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier("history_search_field")

                if !criteria.query.isEmpty {
                    Button {
                        criteria.query = ""
                        onFilterMutated()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15, weight: .regular))
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiChrome)
                    .accessibilityLabel(strings.bi("清空搜索", "Clear search"))
                    .accessibilityIdentifier("history_search_clear_button")
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, criteria.query.isEmpty ? 12 : 0)
            .frame(minHeight: 48)
            .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Menu {
                        ForEach(ShotRatingFilter.allCases, id: \.self) { option in
                            Button {
                                criteria.rating = option
                                onFilterMutated()
                            } label: {
                                if criteria.rating == option {
                                    Label(ratingMenuLabel(option), systemImage: "checkmark")
                                } else {
                                    Text(ratingMenuLabel(option))
                                }
                            }
                        }
                    } label: {
                        menuPillLabel(
                            icon: criteria.rating == .all ? "star" : "star.fill",
                            title: ratingShortLabel(criteria.rating),
                            isActive: criteria.rating != .all
                        )
                    }
                    .accessibilityIdentifier("history_filter_rating_menu")

                    Menu {
                        Button {
                            criteria.beanId = nil
                            onFilterMutated()
                        } label: {
                            if criteria.beanId == nil {
                                Label(strings.bi("全部豆子", "All Beans"), systemImage: "checkmark")
                            } else {
                                Text(strings.bi("全部豆子", "All Beans"))
                            }
                        }

                        if !beanOptions.isEmpty {
                            Divider()
                            ForEach(beanOptions) { option in
                                Button {
                                    criteria.beanId = option.id
                                    onFilterMutated()
                                } label: {
                                    let labelText = "\(option.name) (\(option.count))"
                                    if criteria.beanId == option.id {
                                        Label {
                                            Text(verbatim: labelText)
                                        } icon: {
                                            Image(systemName: "checkmark")
                                        }
                                    } else {
                                        Text(verbatim: labelText)
                                    }
                                }
                            }
                        }
                    } label: {
                        menuPillLabel(
                            icon: criteria.beanId != nil ? "leaf.fill" : "leaf",
                            title: activeBeanLabel,
                            isActive: criteria.beanId != nil,
                            maxTextWidth: 136
                        )
                    }
                    .accessibilityIdentifier("history_filter_bean_menu")

                    Menu {
                        Button {
                            criteria.curveId = nil
                            onFilterMutated()
                        } label: {
                            if criteria.curveId == nil {
                                Label(strings.bi("全部曲线", "All Curves"), systemImage: "checkmark")
                            } else {
                                Text(strings.bi("全部曲线", "All Curves"))
                            }
                        }

                        if !curveOptions.isEmpty {
                            Divider()
                            ForEach(curveOptions) { option in
                                Button {
                                    criteria.curveId = option.id
                                    onFilterMutated()
                                } label: {
                                    let labelText = "\(option.name) (\(option.count))"
                                    if criteria.curveId == option.id {
                                        Label {
                                            Text(verbatim: labelText)
                                        } icon: {
                                            Image(systemName: "checkmark")
                                        }
                                    } else {
                                        Text(verbatim: labelText)
                                    }
                                }
                            }
                        }
                    } label: {
                        menuPillLabel(
                            icon: "waveform.path.ecg",
                            title: activeCurveLabel,
                            isActive: criteria.curveId != nil,
                            maxTextWidth: 136
                        )
                    }
                    .accessibilityIdentifier("history_filter_curve_menu")

                    Button {
                        criteria.onlyWithNotesOrAiReview.toggle()
                        onFilterMutated()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: criteria.onlyWithNotesOrAiReview ? "doc.text.fill" : "doc.text")
                                .font(.system(size: 12, weight: .medium))
                            Text(strings.bi("笔记/AI", "Notes/AI"))
                                .hoyiTypography(.caption, weightOverride: criteria.onlyWithNotesOrAiReview ? 700 : 500, singleLine: true)
                                .fixedSize()
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(criteria.onlyWithNotesOrAiReview ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    .accessibilityIdentifier("history_filter_notes_toggle")

                    if criteria.isActive {
                        Button {
                            criteria = ShotHistoryFilterCriteria()
                            onFilterMutated()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.counterclockwise")
                                    .font(.system(size: 12, weight: .medium))
                                Text(strings.bi("重置", "Reset"))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .fixedSize()
                            }
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
                        .accessibilityIdentifier("history_filter_reset_button")
                    }
                }
            }
        }
    }
}

/// Compact single-line Studio metrics bar summarizing the active filtered history slice (1 MB stack-safe).
private struct HistoryFilterSummaryStrip: View {
    let summary: ShotHistorySummaryMetrics
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var summaryLine: String {
        var parts: [String] = [
            strings.bi(
                "\(summary.totalMatched) 杯",
                summary.totalMatched == 1 ? "1 shot" : "\(summary.totalMatched) shots"
            ),
        ]
        if let avgDuration = summary.averageDurationSeconds {
            let formatted = String(format: "%.1f", avgDuration)
            parts.append(strings.bi("均时 \(formatted)s", "Avg \(formatted)s"))
        }
        if let avgYield = summary.averageYieldGrams {
            let formatted = String(format: "%.1f", avgYield)
            if summary.usesRawScaleFallback {
                parts.append(strings.bi("均秤 \(formatted)g", "Scale \(formatted)g"))
            } else {
                parts.append(strings.bi("均液 \(formatted)g", "Yield \(formatted)g"))
            }
        }
        parts.append(strings.bi("好评 \(summary.likedCount)", "Liked \(summary.likedCount)"))
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "chart.bar.xaxis")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.primary)
            Text(verbatim: summaryLine)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("history_summary_bar")
    }
}

/// Empty-result card when M6b search or filter criteria match zero history records (1 MB stack-safe).
private struct HistorySearchEmptyCard: View {
    let photoWallpaper: Bool
    let onClearFilters: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(theme.muted)
            Text(strings.bi("没有符合筛选条件的记录", "No matching extraction records"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .multilineTextAlignment(.center)
            Text(strings.bi(
                "当前搜索或筛选条件未命中记录，可调整条件或一键清除全部筛选。",
                "No shots match your search or filters. Adjust criteria or clear all filters below."
            ))
            .hoyiTypography(.caption)
            .foregroundStyle(theme.muted)
            .multilineTextAlignment(.center)
            Button(action: onClearFilters) {
                Text(strings.bi("清除筛选", "Clear Filters"))
                    .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    .padding(.horizontal, 16)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .capsule))
            .accessibilityIdentifier("history_clear_filters_empty_button")
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
    }
}

/// Compact calibrated video evidence strip attached directly under `AiAutoShotReviewCardView`.
private struct HistoryAutoReviewEvidenceStripCard: View {
    let moments: [ShotReviewVideoMoment]
    let mediaRecord: ShotMediaRecord
    let videoURL: URL
    let isChinese: Bool
    let photoWallpaper: Bool
    let onSelectMoment: (ShotReviewVideoMoment) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "film.stack")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text(strings.bi("点评对应画面 · 点缩略图 0.5× 慢放定位", "Review Video Moments · Tap for 0.5× seek"))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 0)
            }

            ShotVideoEvidenceStripView(
                moments: moments,
                mediaRecord: mediaRecord,
                videoURL: videoURL,
                isChinese: isChinese,
                onSelectMoment: onSelectMoment
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_auto_review_evidence_strip")
    }
}

/// In-place native Markdown reader card for saved AI analysis reports (zero screenshot round-trip).
/// Supports crisp 4-line collapsed preview, full native `AiMarkdownContentView` with `.textSelection(.enabled)`,
/// calibrated `ShotVideoEvidenceStripView`, and 3 separated actions (Expand/Collapse, Continue Chat, Export Poster).
private struct HistorySavedAiReportCard: View {
    let report: AiAnalysisReport
    let modelLabel: String?
    let dateText: String
    let isExpanded: Bool
    let isChinese: Bool
    let photoWallpaper: Bool
    let mediaRecord: ShotMediaRecord?
    let videoURL: URL?
    let moments: [ShotReviewVideoMoment]
    let onToggleExpand: () -> Void
    let onContinueChat: () -> Void
    let onExportPoster: () -> Void
    let onSelectMoment: (ShotReviewVideoMoment) -> Void
    let onRequestOpenExternalURL: (URL) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var collapsedPreview: String {
        AiReportMarkdownParser.plainText(from: report.markdownBody)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: onToggleExpand) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(report.title)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            Text(verbatim: dateText)
                                .hoyiTypography(.navBottomLabel, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                            if let modelLabel, !modelLabel.isEmpty {
                                Text(verbatim: "· \(modelLabel)")
                                    .hoyiTypography(.navBottomLabel, singleLine: true)
                                    .foregroundStyle(theme.muted)
                                    .lineLimit(1)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .padding(.top, 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.hoyiChrome(scaleOnPress: false))

            if isExpanded {
                AiMarkdownContentView(
                    markdown: report.markdownBody,
                    onRequestOpenExternalURL: onRequestOpenExternalURL
                )
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
            } else if !collapsedPreview.isEmpty {
                Button(action: onToggleExpand) {
                    Text(collapsedPreview)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.hoyiChrome(scaleOnPress: false))
            }

            if let mediaRecord, let videoURL, !moments.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 5) {
                        Image(systemName: "film")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(theme.pressure)
                        Text(strings.bi("报告关键瞬间 · 点缩略图 0.5× 定位", "Cited Moments · Tap for 0.5× seek"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                    ShotVideoEvidenceStripView(
                        moments: moments,
                        mediaRecord: mediaRecord,
                        videoURL: videoURL,
                        isChinese: isChinese,
                        onSelectMoment: onSelectMoment
                    )
                }
                .hoyiTypeBoundary()
            }

            HStack(spacing: 6) {
                Button(action: onToggleExpand) {
                    HStack(spacing: 4) {
                        Image(systemName: isExpanded ? "rectangle.compress.vertical" : "doc.plaintext")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(
                            isExpanded
                                ? strings.bi("收起", "Collapse")
                                : strings.bi("展开全文", "Expand")
                        )
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("history_saved_ai_report_toggle_\(report.id)")

                Button(action: onContinueChat) {
                    HStack(spacing: 4) {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(strings.bi("继续本杯对话", "Continue Chat"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.74)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("history_saved_ai_report_continue_\(report.id)")

                Button(action: onExportPoster) {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 12.5, weight: .semibold))
                        Text(strings.bi("导出长图", "Export Poster"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.74)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("history_saved_ai_report_export_\(report.id)")
            }
            .hoyiTypeBoundary()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_saved_ai_report_\(report.id)")
    }
}
