import HoyiData
import HoyiPresentation
import SwiftUI

/// History list/detail view with:
/// - Proportional two-pane list/detail (`360pt` / `304pt` compact) on `>=840pt` (`decision.twoPaneAllowed`).
/// - Clean localized status pill + subtle raw status code & sample count metadata (de-duplicated).
/// - Auto-scaled saved TSV sample curve replay via `HistoryReplayCanvasChart` + persistent uncalibrated scale notice.
/// - Inline `BrewJournal` tasting review (7 quick flavor chips, 3-tier 1/3/5 rating preserving synced 2/4),
///   one-tap bean deduction revert, dual-shot comparison, and ShotShare/CSV workbench triggers.
struct HistoryListAndDetailView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var loadedSamples: [ShotPoint] = []
    @State private var loadedShotId: String?
    @State private var showingNarrowDetail: Bool = false
    @State private var pendingDeleteEntry: ShotHistoryEntry?
    @State private var pendingRevertEntry: ShotHistoryEntry?
    @State private var showingComparison: Bool = false
    @State private var showingShareWorkbench: Bool = false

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
        return "\(entry.id)|\(entry.status.rawValue)|\(entry.endedAtMs ?? 0)|\(store.selectedDestination == .history)"
    }

    private var selectedEntry: ShotHistoryEntry? {
        guard let id = store.selectedHistoryId else { return store.historyEntries.first }
        return store.historyEntries.first(where: { $0.id == id }) ?? store.historyEntries.first
    }

    var body: some View {
        Group {
            if store.historyEntries.isEmpty {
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
            syncReviewDraftIfNeeded(force: false)
        }
        .task(id: sampleReloadKey) {
            syncReviewDraftIfNeeded(force: false)
            await loadSamplesForSelected()
        }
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
                    initialSamples: loadedShotId == entry.id ? loadedSamples : []
                )
            }
        }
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
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - List Pane

    private var historyListThemeIdentity: String {
        "history|\(theme.isDark)|\(theme.isStudio)|\(theme.appearance.palette.rawValue)|\(store.language.rawValue)|\(store.fontSize.rawValue)"
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            if decision.navigation == .rail {
                HStack {
                    Text(strings("ui_history"))
                        .hoyiTypography(.title, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(store.historyEntries.count)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }

            if decision.twoPaneAllowed {
                ScrollView {
                    historyRows
                }
                .id(historyListThemeIdentity)
            } else {
                historyRows
            }
        }
    }

    private var historyRows: some View {
        LazyVStack(spacing: 8) {
            ForEach(store.historyEntries, id: \.id) { entry in
                let isSelected = decision.twoPaneAllowed && selectedEntry?.id == entry.id
                let curveName = resolvedCurveName(for: entry)
                let notes = store.brewJournalEntries[entry.id]?.notes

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
                            if let rating = notes?.rating, rating > 0 {
                                HStack(spacing: 2) {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(theme.preheatAmber)
                                    Text("\(rating)")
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
            let rawCode = entry.status == .ended ? "ENDED_OBSERVED" : entry.status.rawValue

            ScrollView {
                VStack(alignment: .leading, spacing: decision.compactLandscapeExtraction ? 12 : 16) {
                    // Header with single localized status pill (de-duplicated)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(curveName)
                                .hoyiTypography(decision.compactLandscapeExtraction ? .section : .title, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .lineLimit(2)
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

                    // Auto-scaled saved TSV sample curve replay (locked 4-metric colors)
                    HistoryReplayCanvasChart(
                        points: loadedShotId == entry.id ? loadedSamples : [],
                        axisMode: decision.compactHome ? decision.fullWidthChartAxisMode : decision.chartAxisMode,
                        height: decision.compactLandscapeExtraction ? 176 : 228,
                        photoWallpaper: isPhotoWallpaper
                    )

                    // Subtle raw status code & sample count metadata strip (preserves `history_sample_count_value` UITest ID)
                    HStack(spacing: 10) {
                        Text(rawCode)
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                        Text("·")
                            .foregroundStyle(theme.muted)
                        HStack(spacing: 4) {
                            Text(strings.bi("采样点", "Samples"))
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                            Text(loadedShotId == entry.id ? "\(loadedSamples.count)" : "…")
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .monospacedDigit()
                                .accessibilityIdentifier("history_sample_count_value")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 4)

                    // Mandatory persistent uncalibrated scale weight notice (preserves UITest ID)
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "scalemass")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.muted)
                            .padding(.top, 2)
                        Text(strings("history_scale_disclaimer"))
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
                        HoyiInlineFooterNote(text: reason)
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

                    HoyiHairlineDivider()

                    inlineBrewJournalCard(for: entry).hoyiTypeBoundary()

                    Button(role: .destructive) {
                        pendingDeleteEntry = entry
                    } label: {
                        Text(strings("history_action_delete_shot"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
            }
        }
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
        if let sameCurve = store.historyEntries.first(where: { $0.id != entry.id && $0.curveId == entry.curveId }) {
            return sameCurve
        }
        return store.historyEntries.first(where: { $0.id != entry.id })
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
            case .unknown:
                return (strings.bi("结果未知", "Unknown"), theme.preheatAmber)
            case .ended:
                return (strings("history_status_ended"), theme.success)
            default:
                return (status.rawValue, theme.muted)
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
            case .unknown:
                return (strings.bi("未知", "Unknown"), theme.preheatAmber)
            case .ended:
                return (strings.bi("已结束", "Ended"), theme.success)
            default:
                return (status.rawValue, theme.muted)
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

    private func loadSamplesForSelected() async {
        guard let entry = selectedEntry else {
            loadedSamples = []
            loadedShotId = nil
            return
        }
        let targetId = entry.id
        let samples = await store.loadHistorySamples(id: targetId)
        guard !Task.isCancelled, selectedEntry?.id == targetId else { return }
        loadedSamples = samples
        loadedShotId = targetId
    }
}

// MARK: - Auto-Scaled History Replay Canvas Chart (Locked 4-Metric Colors)

/// Saved-shot 4-metric replay chart that auto-scales its X-axis cleanly to the recorded shot
/// duration (`max(10s, ceil(maxElapsed/5)*5)`) with subtle dashed gridlines and unit labels,
/// never interpolating missing scale gaps, while preserving the 4 immutable metric colors.
private struct HistoryReplayCanvasChart: View {
    private enum Metric: String, CaseIterable, Identifiable {
        case pressure
        case flow
        case temperature
        case weight

        var id: String { rawValue }
    }

    let points: [ShotPoint]
    let axisMode: TaskChartAxisMode
    var height: CGFloat = 228
    var photoWallpaper: Bool = false

    @State private var focusedMetric: Metric = .pressure

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var autoScaledMaxTimeMs: Double {
        let rawMaxMs = Double(points.map(\.elapsedMs).max() ?? 0)
        guard rawMaxMs > 0 else { return 30_000.0 }
        let stepped = ceil(rawMaxMs / 5_000.0) * 5_000.0
        return max(10_000.0, stepped)
    }

    var body: some View {
        let pointsSnapshot = points
        let mode = axisMode
        let activeMetric = focusedMetric
        let gridColor = theme.hairlineColor
        let isDark = theme.isDark
        let pressureColor = theme.pressure
        let flowColor = theme.flow
        let tempColor = theme.temperature
        let weightColor = theme.weight
        let mutedColor = theme.muted
        let maxTimeMs = autoScaledMaxTimeMs

        VStack(alignment: .leading, spacing: 8) {
            if mode == .focusedScale {
                focusedMetricSelector
            } else {
                legendRow
            }

            Canvas(rendersAsynchronously: true) { context, size in
                let leftGutter: CGFloat = mode == .allScales ? 44 : 42
                let rightGutter: CGFloat = mode == .allScales ? 44 : 12
                let topGutter: CGFloat = 12
                let bottomGutter: CGFloat = 22
                let plot = CGRect(
                    x: leftGutter,
                    y: topGutter,
                    width: max(size.width - leftGutter - rightGutter, 1),
                    height: max(size.height - topGutter - bottomGutter, 1)
                )

                // Subtle dashed horizontal gridlines + crisp baseline (no hard wireframe box)
                for step in 0...4 {
                    let y = plot.minY + plot.height * CGFloat(step) / 4.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    let style = step == 4
                        ? StrokeStyle(lineWidth: 0.85)
                        : StrokeStyle(lineWidth: 0.65, dash: [3, 3])
                    context.stroke(grid, with: .color(gridColor), style: style)
                }

                // Y-axis tick labels with units
                if mode == .allScales {
                    Self.drawAxisLabel(context: &context, text: "12 bar", color: pressureColor, point: CGPoint(x: leftGutter - 5, y: plot.minY + 4), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "6 bar", color: mutedColor, point: CGPoint(x: leftGutter - 5, y: plot.midY), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "0 bar", color: pressureColor, point: CGPoint(x: leftGutter - 5, y: plot.maxY - 3), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "60 g", color: weightColor, point: CGPoint(x: plot.maxX + 5, y: plot.minY + 4), anchor: .leading)
                    Self.drawAxisLabel(context: &context, text: "30 g", color: mutedColor, point: CGPoint(x: plot.maxX + 5, y: plot.midY), anchor: .leading)
                    Self.drawAxisLabel(context: &context, text: "0 g", color: weightColor, point: CGPoint(x: plot.maxX + 5, y: plot.maxY - 3), anchor: .leading)
                } else {
                    let range = Self.axisRange(for: activeMetric)
                    let metricColor = Self.metricColor(
                        for: activeMetric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    Self.drawAxisLabel(context: &context, text: range.topLabel, color: metricColor, point: CGPoint(x: leftGutter - 5, y: plot.minY + 4), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: range.midLabel, color: mutedColor, point: CGPoint(x: leftGutter - 5, y: plot.midY), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: range.bottomLabel, color: metricColor, point: CGPoint(x: leftGutter - 5, y: plot.maxY - 3), anchor: .trailing)
                }

                // Auto-scaled time axis labels
                let totalSec = Int(maxTimeMs / 1_000.0)
                Self.drawAxisLabel(context: &context, text: "0s", color: mutedColor, point: CGPoint(x: plot.minX, y: plot.maxY + 12), anchor: .leading)
                Self.drawAxisLabel(context: &context, text: "\(totalSec / 2)s", color: mutedColor, point: CGPoint(x: plot.midX, y: plot.maxY + 12), anchor: .center)
                Self.drawAxisLabel(context: &context, text: "\(totalSec)s", color: mutedColor, point: CGPoint(x: plot.maxX, y: plot.maxY + 12), anchor: .trailing)

                guard !pointsSnapshot.isEmpty else { return }

                let visibleMetrics: [Metric] = mode == .allScales ? Metric.allCases : [activeMetric]
                if visibleMetrics.contains(.pressure) {
                    Self.drawPressureAreaGradient(
                        points: pointsSnapshot,
                        color: pressureColor,
                        isDark: isDark,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs
                    )
                }
                for metric in visibleMetrics {
                    let seriesColor = Self.metricColor(
                        for: metric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    Self.drawSeries(
                        metric: metric,
                        points: pointsSnapshot,
                        color: seriesColor,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs,
                        lineWidth: mode == .focusedScale ? 2.6 : 2.2
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        }
    }

    private var legendRow: some View {
        HStack(spacing: 14) {
            ForEach(Metric.allCases) { metric in
                HStack(spacing: 5) {
                    Circle()
                        .fill(color(for: metric))
                        .frame(width: 8, height: 8)
                    Text(label(for: metric))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var focusedMetricSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Metric.allCases) { metric in
                    let selected = focusedMetric == metric
                    Button {
                        focusedMetric = metric
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(color(for: metric))
                                .frame(width: 8, height: 8)
                            Text(label(for: metric))
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(selected ? .hoyiTinted(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                }
            }
        }
    }

    private func color(for metric: Metric) -> Color {
        switch metric {
        case .pressure: return theme.pressure
        case .flow: return theme.flow
        case .temperature: return theme.temperature
        case .weight: return theme.weight
        }
    }

    private func label(for metric: Metric) -> String {
        switch metric {
        case .pressure: return strings("task_chart_pressure")
        case .flow: return strings("task_chart_flow")
        case .temperature: return strings("task_chart_temperature")
        case .weight: return strings("task_chart_weight")
        }
    }

    nonisolated private static func drawPressureAreaGradient(
        points: [ShotPoint],
        color: Color,
        isDark: Bool,
        in context: inout GraphicsContext,
        plot: CGRect,
        maxTimeMs: Double
    ) {
        var segmentPoints: [MonotoneCubicPoint] = []
        let gradient = Gradient(colors: [
            color.opacity(isDark ? 0.20 : 0.13),
            color.opacity(0.01)
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: plot.midX, y: plot.minY),
            endPoint: CGPoint(x: plot.midX, y: plot.maxY)
        )

        func flushSegment() {
            defer { segmentPoints.removeAll(keepingCapacity: true) }
            guard segmentPoints.count >= 2 else { return }
            let cubics = MonotoneCubicSpline.cubics(points: segmentPoints)
            guard let first = cubics.first, let last = cubics.last else { return }
            var fillPath = Path()
            fillPath.move(to: CGPoint(x: first.start.x, y: Double(plot.maxY)))
            fillPath.addLine(to: CGPoint(x: first.start.x, y: first.start.y))
            for cubic in cubics {
                fillPath.addCurve(
                    to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                    control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                    control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                )
            }
            fillPath.addLine(to: CGPoint(x: last.end.x, y: Double(plot.maxY)))
            fillPath.closeSubpath()
            context.fill(fillPath, with: shading)
        }

        for sample in points {
            guard let normalizedY = normalizedValue(for: .pressure, in: sample) else {
                flushSegment()
                continue
            }
            let xRatio = min(max(Double(sample.elapsedMs) / maxTimeMs, 0), 1)
            let clampedY = min(max(normalizedY, 0), 1)
            segmentPoints.append(
                MonotoneCubicPoint(
                    x: Double(plot.minX) + xRatio * Double(plot.width),
                    y: Double(plot.maxY) - clampedY * Double(plot.height)
                )
            )
        }
        flushSegment()
    }

    nonisolated private static func drawSeries(
        metric: Metric,
        points: [ShotPoint],
        color: Color,
        in context: inout GraphicsContext,
        plot: CGRect,
        maxTimeMs: Double,
        lineWidth: CGFloat
    ) {
        var path = Path()
        var segmentPoints: [MonotoneCubicPoint] = []

        func flushSegment() {
            defer { segmentPoints.removeAll(keepingCapacity: true) }
            guard segmentPoints.count >= 2 else { return }
            let cubics = MonotoneCubicSpline.cubics(points: segmentPoints)
            guard let first = cubics.first else { return }
            path.move(to: CGPoint(x: first.start.x, y: first.start.y))
            for cubic in cubics {
                path.addCurve(
                    to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                    control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                    control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                )
            }
        }

        for sample in points {
            guard let normalizedY = normalizedValue(for: metric, in: sample) else {
                // Break curve across missing scale samples (zero interpolation across gaps).
                flushSegment()
                continue
            }
            let xRatio = min(max(Double(sample.elapsedMs) / maxTimeMs, 0), 1)
            let clampedY = min(max(normalizedY, 0), 1)
            segmentPoints.append(
                MonotoneCubicPoint(
                    x: Double(plot.minX) + xRatio * Double(plot.width),
                    y: Double(plot.maxY) - clampedY * Double(plot.height)
                )
            )
        }
        flushSegment()

        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    nonisolated private static func normalizedValue(for metric: Metric, in sample: ShotPoint) -> Double? {
        switch metric {
        case .pressure:
            return Double(sample.pressureTenthsBar) / 120.0
        case .flow:
            return Double(sample.machineFlowTenthsMlPerSecond) / 100.0
        case .temperature:
            return (Double(sample.temperatureHundredthsC) / 100.0 - 70.0) / 35.0
        case .weight:
            guard let weightHundredths = sample.weightHundredthsGram else { return nil }
            return Double(weightHundredths) / 6_000.0
        }
    }

    nonisolated private static func axisRange(for metric: Metric) -> (topLabel: String, midLabel: String, bottomLabel: String) {
        switch metric {
        case .pressure: return ("12 bar", "6 bar", "0 bar")
        case .flow: return ("10 ml/s", "5 ml/s", "0 ml/s")
        case .temperature: return ("105 °C", "88 °C", "70 °C")
        case .weight: return ("60 g", "30 g", "0 g")
        }
    }

    nonisolated private static func metricColor(
        for metric: Metric,
        pressure: Color,
        flow: Color,
        temperature: Color,
        weight: Color
    ) -> Color {
        switch metric {
        case .pressure: return pressure
        case .flow: return flow
        case .temperature: return temperature
        case .weight: return weight
        }
    }

    nonisolated private static func drawAxisLabel(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        point: CGPoint,
        anchor: UnitPoint
    ) {
        context.draw(
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(color),
            at: point,
            anchor: anchor
        )
    }
}
