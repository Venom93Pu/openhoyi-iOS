import HoyiData
import HoyiPresentation
import SwiftUI

/// M1 Basic History view:
/// - Two-pane list/detail on `>=840pt` (`decision.twoPaneAllowed`).
/// - Clearly distinguishes `ENDED_OBSERVED` vs `UNKNOWN`.
/// - Renders saved TSV sample curve via `LiveExtractionCanvasChart` with the mandatory
///   persistent "uncalibrated scale weight" notice.
struct HistoryListAndDetailView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var loadedSamples: [ShotPoint] = []
    @State private var loadedShotId: String?
    @State private var showingNarrowDetail: Bool = false
    @State private var pendingDeleteEntry: ShotHistoryEntry?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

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
        .background(theme.page)
        .task(id: sampleReloadKey) {
            await loadSamplesForSelected()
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
                        HStack(spacing: 8) {
                            Text(curveName)
                                .hoyiTypography(.action, weightOverride: isSelected ? 700 : 500)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            statusBadge(for: entry.status)
                        }

                        HStack(spacing: 10) {
                            Text(formattedTimestamp(entry.startedAtMs))
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(theme.muted)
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

                    // Summary stats (4 compact inline columns on compact landscape so the replay chart stays above the fold)
                    let statColumns: [GridItem] = decision.compactLandscapeExtraction
                        ? Array(repeating: GridItem(.flexible(), spacing: 6), count: 4)
                        : [GridItem(.adaptive(minimum: 120), spacing: 8)]
                    LazyVGrid(columns: statColumns, spacing: decision.compactLandscapeExtraction ? 6 : 8) {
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

                    Button(role: .destructive) {
                        pendingDeleteEntry = entry
                    } label: {
                        Text(strings("history_action_delete_shot"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }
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

    private func statTile(label: String, value: String, valueIdentifier: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
            Text(value)
                .hoyiTypography(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityIdentifier(valueIdentifier ?? "")
        }
        .padding(10)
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
        let samples = await store.loadHistorySamples(id: entry.id)
        loadedSamples = samples
        loadedShotId = entry.id
    }
}
