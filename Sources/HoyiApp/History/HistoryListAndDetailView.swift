import HoyiData
import HoyiPresentation
import SwiftUI

/// History list/detail view with:
/// - Two-pane list/detail on `>=840pt` (`decision.twoPaneAllowed`).
/// - Clearly distinguishes `ENDED_OBSERVED` vs `UNKNOWN`.
/// - Saved TSV sample curve replay via `LiveExtractionCanvasChart` + persistent uncalibrated scale notice.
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
        if case .photo = store.pageBackgroundConfig.choice {
            return true
        }
        return false
    }

    private var cardBackground: Color {
        isPhotoWallpaper ? theme.surface.opacity(0.95) : theme.surface
    }

    private var elevatedBackground: Color {
        isPhotoWallpaper ? theme.page.opacity(0.94) : theme.page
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
                HStack(alignment: .top, spacing: decision.compactHome ? 12 : 16) {
                    listPane
                        .frame(maxWidth: decision.compactHome ? 240 : 360)
                    detailPane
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
                                Text(strings("history_back_to_list"))
                            }
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(theme.surface))
                            .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        detailPane
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            } else {
                ScrollView {
                    listPane
                        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            }
        }
        .background(store.pageBackgroundConfig.isBackdropActive ? Color.clear : theme.page)
        .onChange(of: selectedEntry?.id) { _, _ in
            syncReviewDraftIfNeeded(force: false)
        }
        .task(id: sampleReloadKey) {
            syncReviewDraftIfNeeded(force: false)
            await loadSamplesForSelected()
        }
        .sheet(isPresented: $showingComparison) {
            if let entry = selectedEntry {
                DualShotComparisonView(
                    store: store,
                    initialShotA: entry,
                    initialShotB: suggestedComparisonPartner(for: entry)
                )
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

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(strings("ui_history"))
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(store.historyEntries.count)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            if decision.twoPaneAllowed {
                ScrollView {
                    historyRows
                }
            } else {
                historyRows
            }
        }
    }

    private var historyRows: some View {
        LazyVStack(spacing: 8) {
            ForEach(store.historyEntries, id: \.id) { entry in
                let isSelected = selectedEntry?.id == entry.id
                let curveName = store.factoryCurveCatalog?.curve(id: entry.curveId)?.name ?? entry.curveId

                Button {
                    store.selectedHistoryId = entry.id
                    if !decision.twoPaneAllowed {
                        showingNarrowDetail = true
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(curveName)
                            .hoyiTypography(.action, weightOverride: isSelected ? 700 : 500)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 6) {
                            Text(formattedTimestamp(entry.startedAtMs))
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            if let elapsed = entry.elapsedMs {
                                Text(String(format: "%.1fs", Double(elapsed) / 1_000.0))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                    .monospacedDigit()
                            }
                            if let weight = entry.weightHundredthsGram {
                                Text(String(format: "%.1f g", Double(weight) / 100.0))
                                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                                    .foregroundStyle(theme.weight)
                                    .monospacedDigit()
                            }
                            Spacer(minLength: 4)
                            statusBadge(for: entry.status)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(isSelected ? theme.selected : theme.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.cardRadius)
                            .stroke(isSelected ? theme.primary : theme.border, lineWidth: isSelected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("history_row_\(entry.id)")
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let entry = selectedEntry {
            let curveName = store.factoryCurveCatalog?.curve(id: entry.curveId)?.name ?? entry.curveId
            ScrollView {
                VStack(alignment: .leading, spacing: decision.compactLandscapeExtraction ? 10 : 14) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(curveName)
                                .hoyiTypography(decision.compactLandscapeExtraction ? .section : .title)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Text(formattedTimestamp(entry.startedAtMs))
                                .hoyiTypography(decision.compactLandscapeExtraction ? .navBottomLabel : .auxiliary)
                                .foregroundStyle(theme.muted)
                        }
                        Spacer(minLength: 8)
                        statusBadge(for: entry.status)
                    }

                    // Mandatory distinction warning when outcome is UNKNOWN
                    if entry.status == .unknown {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.preheatAmber)
                            Text(strings("history_unknown_warning"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.warningSurface))
                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.warningBorder, lineWidth: 1))
                    }

                    // Summary stats (weighted single row on compact landscape so ENDED_OBSERVED never truncates)
                    if decision.compactLandscapeExtraction {
                        HStack(spacing: 6) {
                            statTile(
                                label: strings("history_duration"),
                                value: entry.elapsedMs.map { String(format: "%.1f s", Double($0) / 1_000.0) } ?? "—",
                                compact: true
                            )
                            .frame(maxWidth: .infinity)
                            statTile(
                                label: strings("history_end_scale"),
                                value: entry.weightHundredthsGram.map { String(format: "%.1f g", Double($0) / 100.0) } ?? "—",
                                compact: true
                            )
                            .frame(maxWidth: .infinity)
                            statTile(
                                label: strings.bi("状态编码", "Outcome"),
                                value: entry.status == .ended ? "ENDED_OBSERVED" : entry.status.rawValue,
                                compact: true
                            )
                            .layoutPriority(1)
                            .frame(minWidth: 136)
                            statTile(
                                label: strings.bi("采样点数", "Samples"),
                                value: loadedShotId == entry.id ? "\(loadedSamples.count)" : "…",
                                valueIdentifier: "history_sample_count_value",
                                compact: true
                            )
                            .frame(maxWidth: .infinity)
                        }
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8)], spacing: 8) {
                            statTile(
                                label: strings("history_duration"),
                                value: entry.elapsedMs.map { String(format: "%.1f s", Double($0) / 1_000.0) } ?? "—"
                            )
                            statTile(
                                label: strings("history_end_scale"),
                                value: entry.weightHundredthsGram.map { String(format: "%.1f g", Double($0) / 100.0) } ?? "—"
                            )
                            statTile(
                                label: strings.bi("状态编码", "Outcome"),
                                value: entry.status == .ended ? "ENDED_OBSERVED" : entry.status.rawValue
                            )
                            statTile(
                                label: strings.bi("采样点数", "Samples"),
                                value: loadedShotId == entry.id ? "\(loadedSamples.count)" : "…",
                                valueIdentifier: "history_sample_count_value"
                            )
                        }
                    }

                    // Saved TSV sample curve replay
                    LiveExtractionCanvasChart(
                        points: loadedShotId == entry.id ? loadedSamples : [],
                        axisMode: decision.compactHome ? decision.fullWidthChartAxisMode : decision.chartAxisMode,
                        height: decision.compactLandscapeExtraction ? 168 : 220
                    )

                    // Mandatory persistent uncalibrated scale weight notice
                    HStack(spacing: 8) {
                        Image(systemName: "scalemass")
                            .foregroundStyle(theme.muted)
                        Text(strings("history_scale_disclaimer"))
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history_scale_disclaimer_banner")

                    if let reason = entry.reason, !reason.isEmpty {
                        Text(reason)
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)
                    }

                    if entry.status == .ended {
                        HStack(spacing: 10) {
                            Button {
                                showingComparison = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "chart.xyaxis.line")
                                    Text(strings("journal_compare"))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("history_compare_button")

                            Button {
                                showingShareWorkbench = true
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text(strings.bi("海报 / CSV", "Poster / CSV"))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                }
                                .hoyiTypography(.action, weightOverride: 700)
                                .foregroundStyle(theme.onPrimary)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("history_share_button")
                        }
                    }

                    inlineBrewJournalCard(for: entry)

                    Button(role: .destructive) {
                        pendingDeleteEntry = entry
                    } label: {
                        Text(strings("history_action_delete_shot"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }
        }
    }

    // MARK: - Inline BrewJournal Tasting Review

    private func inlineBrewJournalCard(for entry: ShotHistoryEntry) -> some View {
        let journal = store.brewJournalEntries[entry.id]
        let notes = journal?.notes

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(strings("history_preview_personal_review"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer()
                if let rating = reviewRating, rating == 2 || rating == 4 {
                    Text(strings.bi("已同步评分 \(rating)/5", "Synced \(rating)/5"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(theme.selected))
                        .overlay(Capsule().stroke(theme.primary.opacity(0.4), lineWidth: 1))
                }
            }

            if let beanName = notes?.beanName, !beanName.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "leaf.fill")
                        .foregroundStyle(theme.primary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(beanName)
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(theme.ink)
                        if let doseMg = notes?.doseMg {
                            Text("\(strings("journal_dose")) \(BeanQuantity.formatGrams(doseMg)) g")
                                .hoyiTypography(.navBottomLabel)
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
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.alarm)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(cardBackground))
                                .overlay(Capsule().stroke(theme.alarm.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("history_revert_bean_button")
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }

            if let reviewStatusMessage {
                Text(reviewStatusMessage)
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(reviewStatusIsError ? theme.alarm : theme.success)
            }

            // 3-tier quick rating (1 / 3 / 5) while preserving synced 2 / 4 ratings unchanged.
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(strings("review_rating_label"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    if reviewRating != nil {
                        Button(strings("bean_v3_rating_clear")) {
                            reviewRating = nil
                        }
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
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
                    .hoyiTypography(.navBottomLabel, weightOverride: 700)
                    .foregroundStyle(theme.muted)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 84), spacing: 8)], spacing: 8) {
                    ForEach(Self.quickFlavorTagKeys, id: \.self) { tagKey in
                        let label = strings(tagKey)
                        let selected = tasteContainsToken(label)
                        Button {
                            toggleFlavorTag(label)
                        } label: {
                            Text(label)
                                .hoyiTypography(.navBottomLabel, weightOverride: selected ? 700 : 500)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(selected ? theme.primary : elevatedBackground))
                                .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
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
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(theme.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.plain)

            if showExpectationField {
                reviewField(label: strings("journal_expectation"), placeholder: strings("journal_expectation_hint"), text: $reviewExpectation)
            }

            Button {
                Task { await saveBrewJournalReview(for: entry) }
            } label: {
                Text(strings("journal_save"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
            }
            .buttonStyle(.plain)
            .disabled(isSavingReview)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func ratingTierButton(score: Int, title: String) -> some View {
        let selected = reviewRating == score
        return Button {
            reviewRating = score
        } label: {
            Text(title)
                .hoyiTypography(.navBottomLabel, weightOverride: selected ? 700 : 500)
                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(selected ? theme.primary : cardBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(selected ? theme.primary : theme.border, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func reviewField(label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                .foregroundStyle(theme.muted)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
        }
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

    private func statusBadge(for status: ShotStatus) -> some View {
        let isUnknown = status == .unknown
        let isEnded = status == .ended
        let text: String
        let tint: Color
        if isUnknown {
            text = "UNKNOWN"
            tint = theme.preheatAmber
        } else if isEnded {
            text = "ENDED_OBSERVED"
            tint = theme.success
        } else {
            text = status.rawValue
            tint = theme.muted
        }

        return Text(text)
            .hoyiTypography(.navBottomLabel, weightOverride: 700)
            .foregroundStyle(tint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(theme.isDark ? 0.20 : 0.12)))
            .overlay(Capsule().stroke(tint.opacity(0.5), lineWidth: 1))
    }

    private func statTile(label: String, value: String, valueIdentifier: String? = nil, compact: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(value)
                .hoyiTypography(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .allowsTightening(true)
                .minimumScaleFactor(0.55)
                .accessibilityIdentifier(valueIdentifier ?? "")
        }
        .padding(compact ? 8 : 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func formattedTimestamp(_ ms: Int64) -> String {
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
