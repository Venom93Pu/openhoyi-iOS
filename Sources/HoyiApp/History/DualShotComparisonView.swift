import HoyiData
import HoyiPresentation
import HoyiSession
import SwiftUI

/// Dual-shot comparison sheet rendering:
/// - Sticky compact `Shot A / Shot B` legend + A/B consistency badge + compact Δ summary strip at top.
/// - Collapsible full-width A/B `P–Q` phase portrait overlay (`ShotPhasePortraitCanvasView`) synced
///   bidirectionally with the shared `scrubbedTimeMs` cursor.
/// - Full-width A vs B consistency scorecard (`ShotConsistencyCardView`) with 4 weighted drift factors.
/// - 6 standard comparison `Canvas` charts (`pressure`, `water`, `waterFlow`, `temperature`, `weight`, `yield`)
///   plus on-demand monochrome `leverOpening` (`#372` / `#379`) when at least one cup recorded physical left-lever
///   opening samples; `FLOW` (scale derivative) stays live-only.
/// - `曲线 N/6` (`N/7` when lever data is present) curve selector sheet.
/// - Display-only `#378` static zero-phase smoothing (`store.chartDisplaySmoother`, `.leverOpening` exempt)
///   while interactive scrub readouts and Δ summaries always use 100% raw unsmoothed observations.
/// - Shot A solid stroke vs Shot B dashed stroke with fixed semantic metric colors.
struct DualShotComparisonView: View {
    private static let baseComparisonMetrics: [ComparisonMetric] = [
        .pressure,
        .water,
        .waterFlow,
        .temperature,
        .weight,
        .yield,
    ]

    let store: AppShellStore
    let initialShotA: ShotHistoryEntry
    let initialShotB: ShotHistoryEntry?
    var onDismiss: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var shotAId: String
    @State private var shotBId: String?
    @State private var samplesA: [ShotPoint] = []
    @State private var samplesB: [ShotPoint] = []
    @State private var stageMarkersA: [ShotStageMarker] = []
    @State private var stageMarkersB: [ShotStageMarker] = []
    @State private var isLoading: Bool = false
    @State private var scrubbedTimeMs: Int64?
    @State private var swapHapticTrigger: Int = 0
    @State private var scrubSnapHapticTrigger: Int = 0
    @State private var visibleMetrics: Set<ComparisonMetric> = Set(baseComparisonMetrics)
    @State private var showSeriesSelector: Bool = false
    @State private var isPhasePortraitExpanded: Bool = true
    @State private var phaseProjectionA: ShotPhasePortraitProjection? = nil
    @State private var phaseProjectionB: ShotPhasePortraitProjection? = nil
    @State private var dualConsistencyReport: ShotConsistencyReport? = nil

    init(
        store: AppShellStore,
        initialShotA: ShotHistoryEntry,
        initialShotB: ShotHistoryEntry? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.store = store
        self.initialShotA = initialShotA
        self.initialShotB = initialShotB
        self.onDismiss = onDismiss
        _shotAId = State(initialValue: initialShotA.id)
        _shotBId = State(initialValue: initialShotB?.id)
    }

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var entryA: ShotHistoryEntry? {
        if let found = store.historyEntries.first(where: { $0.id == shotAId }) {
            return found
        }
        if shotAId == initialShotA.id { return initialShotA }
        if shotAId == initialShotB?.id { return initialShotB }
        return nil
    }

    private var entryB: ShotHistoryEntry? {
        guard let shotBId else { return nil }
        if let found = store.historyEntries.first(where: { $0.id == shotBId }) {
            return found
        }
        if shotBId == initialShotB?.id { return initialShotB }
        if shotBId == initialShotA.id { return initialShotA }
        return nil
    }

    private var alignedPair: (a: ExtractionReference.Timeline, b: ExtractionReference.Timeline, invalid: Bool) {
        do {
            let a = try ExtractionReference.align(samplesA)
            let b = try ExtractionReference.align(samplesB)
            return (a, b, false)
        } catch {
            return (
                ExtractionReference.Timeline(points: [], observedOrigin: false),
                ExtractionReference.Timeline(points: [], observedOrigin: false),
                true
            )
        }
    }

    private var alignedStageMarkersA: [ShotStageMarker] {
        ExtractionReference.alignStageMarkers(raw: samplesA, markers: stageMarkersA)
    }

    private var alignedStageMarkersB: [ShotStageMarker] {
        ExtractionReference.alignStageMarkers(raw: samplesB, markers: stageMarkersB)
    }

    private var chartProjection: ComparisonChartData? {
        let pair = alignedPair
        guard !pair.invalid else { return nil }
        let markersAMs = ExtractionReference.alignMarkers(
            raw: samplesA,
            markersMs: stageMarkersA.map(\.elapsedMs)
        )
        let markersBMs = ExtractionReference.alignMarkers(
            raw: samplesB,
            markersMs: stageMarkersB.map(\.elapsedMs)
        )
        return try? ComparisonChartProjection.build(
            points: pair.a.points,
            reference: pair.b.points,
            stageMarkersMs: markersAMs,
            referenceStageMarkersMs: markersBMs
        )
    }

    private var reloadKey: String {
        "\(shotAId)|\(shotBId ?? "none")"
    }

    private func selectorFraction(hasLeverOpening: Bool) -> (visible: Int, total: Int) {
        let baseVisible = visibleMetrics.intersection(Self.baseComparisonMetrics).count
        let normalizedBase = max(baseVisible, 1)
        if hasLeverOpening {
            let leverOn = store.chartSeriesSelection.leverOpeningVisible
            return (normalizedBase + (leverOn ? 1 : 0), Self.baseComparisonMetrics.count + 1)
        }
        return (normalizedBase, Self.baseComparisonMetrics.count)
    }

    private func displayedMetrics(hasLeverOpening: Bool) -> [ComparisonMetric] {
        var result = Self.baseComparisonMetrics.filter { visibleMetrics.contains($0) }
        if result.isEmpty {
            result = [.pressure]
        }
        if hasLeverOpening && store.chartSeriesSelection.leverOpeningVisible {
            result.append(.leverOpening)
        }
        return result
    }

    private func toggleComparisonMetric(_ metric: ComparisonMetric) {
        if metric == .leverOpening {
            let nextVisible = !store.chartSeriesSelection.leverOpeningVisible
            Task { await store.setLeverOpeningCurveVisible(nextVisible) }
            return
        }
        if visibleMetrics.contains(metric) {
            let next = visibleMetrics.subtracting([metric])
            if !next.isEmpty {
                visibleMetrics = next
            }
        } else {
            visibleMetrics.insert(metric)
        }
    }

    var body: some View {
        let pair = alignedPair
        let projection = chartProjection
        let hasLeverOpening = projection?.series(for: .leverOpening) != nil
        let metricsToRender = displayedMetrics(hasLeverOpening: hasLeverOpening)
        let fraction = selectorFraction(hasLeverOpening: hasLeverOpening)
        let smoother = store.chartDisplaySmoother
        let summaryA = entryA.map { ComparisonDifferences.summarize(status: $0.status, points: samplesA) } ?? [:]
        let summaryB = entryB.map { ComparisonDifferences.summarize(status: $0.status, points: samplesB) } ?? [:]

        NavigationStack {
            GeometryReader { outerGeo in
                let useTwoColumnMetrics = outerGeo.size.width >= 640

                VStack(spacing: 0) {
                    // Sticky compact Shot A / Shot B legend + Δ summary bar + `曲线 N/6` (`N/7`) selector
                    stickyLegendAndDeltaBar(
                        entryA: entryA,
                        entryB: entryB,
                        summaryA: summaryA,
                        summaryB: summaryB,
                        selectorFraction: fraction,
                        consistencyScore: dualConsistencyReport?.score
                    )
                    .hoyiTypeBoundary()

                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            shotSelectorsCard.hoyiTypeBoundary()
                            originNotice(pairA: pair.a, pairB: pair.b, invalid: pair.invalid).hoyiTypeBoundary()

                            if let entryA, let entryB {
                                if let projA = phaseProjectionA, let projB = phaseProjectionB {
                                    DualShotPhasePortraitCardView(
                                        projectionA: projA,
                                        projectionB: projB,
                                        isExpanded: isPhasePortraitExpanded,
                                        photoWallpaper: isPhotoWallpaper,
                                        externalCursorElapsedMs: scrubbedTimeMs,
                                        onToggleExpanded: {
                                            isPhasePortraitExpanded.toggle()
                                        },
                                        onScrubElapsedMsChanged: { rawMs in
                                            handlePhasePortraitScrub(
                                                rawMs: rawMs,
                                                alignedA: pair.a.points,
                                                alignedB: pair.b.points
                                            )
                                        }
                                    )
                                    .hoyiTypeBoundary()
                                }

                                if let report = dualConsistencyReport {
                                    dualShotConsistencyCard(
                                        report: report,
                                        compactLandscape: useTwoColumnMetrics
                                    )
                                    .hoyiTypeBoundary()
                                }

                                differencesCard(entryA: entryA, entryB: entryB, summaryA: summaryA, summaryB: summaryB).hoyiTypeBoundary()
                            } else if entryB == nil {
                                infoBanner(strings("history_cup_second_pending"))
                            }

                            scrubControlBar(
                                projection: projection,
                                alignedA: pair.a.points,
                                alignedB: pair.b.points
                            )
                            .hoyiTypeBoundary()

                            // 6 standard comparison cards (`waterFlow` included) + on-demand monochrome `leverOpening`.
                            // Display curves apply `#378` static zero-phase smoothing; scrub & Δ stay 100% raw.
                            let metricColumns = useTwoColumnMetrics
                                ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                                : [GridItem(.flexible())]
                            LazyVGrid(columns: metricColumns, spacing: 12) {
                                ForEach(metricsToRender, id: \.self) { metric in
                                    let series = projection?.series(for: metric)
                                    comparisonMetricCard(
                                        metric: metric,
                                        series: series,
                                        projection: projection,
                                        alignedA: pair.a.points,
                                        alignedB: pair.b.points,
                                        smoother: smoother
                                    )
                                    .hoyiTypeBoundary()
                                }
                            }
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("comparison_5_metrics_container")
                            .hoyiTypeBoundary()
                        }
                        .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                        .padding(.top, 14)
                        .padding(.bottom, 24)
                    }
                }
            }
            .hoyiTypeBoundary()
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
            .hoyiHaptic(.selection, trigger: swapHapticTrigger)
            .hoyiHaptic(.selection, trigger: scrubSnapHapticTrigger)
            .navigationTitle(strings("journal_compare_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(theme.surface, for: .navigationBar)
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
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        swapCups()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 13, weight: .medium))
                            Text(strings("task_comparison_swap"))
                        }
                    }
                    .disabled(shotBId == nil)
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .sheet(isPresented: $showSeriesSelector) {
                ComparisonSeriesSelectorSheet(
                    baseMetrics: Self.baseComparisonMetrics,
                    visibleBaseMetrics: visibleMetrics,
                    leverAvailable: hasLeverOpening,
                    leverVisible: store.chartSeriesSelection.leverOpeningVisible,
                    colorFor: metricColor,
                    titleFor: comparisonMetricTitle,
                    onToggle: toggleComparisonMetric
                )
                .hoyiTypeBoundary()
            }
            .task(id: reloadKey) {
                await loadSelectedShots()
            }
        }
    }

    // MARK: - Sticky Legend & Compact Delta Summary Bar

    private func stickyLegendAndDeltaBar(
        entryA: ShotHistoryEntry?,
        entryB: ShotHistoryEntry?,
        summaryA: [ComparisonDifferences.Metric: ComparisonDifferences.Reading],
        summaryB: [ComparisonDifferences.Metric: ComparisonDifferences.Reading],
        selectorFraction: (visible: Int, total: Int),
        consistencyScore: Int?
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    strokeSample(dashed: false, color: theme.pressure)
                    Text("A")
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    Text(entryA.map(shortCurveTitle(for:)) ?? "—")
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }

                    HStack(spacing: 6) {
                        strokeSample(dashed: true, color: theme.weight)
                        Text("B")
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                        Text(entryB.map(shortCurveTitle(for:)) ?? strings.bi("未选", "None"))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }

                    if !alignedStageMarkersA.isEmpty || !alignedStageMarkersB.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease")
                                .font(.system(size: 10, weight: .semibold))
                            Text(strings("comparison_stage_markers_legend"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        }
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                    }

                Spacer(minLength: 4)

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                }

                Button {
                    showSeriesSelector = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                        Text(strings.format("chart_series_count_dynamic", selectorFraction.visible, selectorFraction.total))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .monospacedDigit()
                    }
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                    .overlay(Capsule(style: .continuous).strokeBorder(theme.cardBorderStroke, lineWidth: 0.5))
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityIdentifier("comparison_series_selector_button")
            }

            if entryA != nil, entryB != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if let consistencyScore {
                            compactConsistencyScoreChip(score: consistencyScore)
                        }
                        ForEach(ComparisonDifferences.Metric.allCases, id: \.self) { metric in
                            let a = summaryA[metric] ?? .missing(.noSamples)
                            let b = summaryB[metric] ?? .missing(.noSamples)
                            compactDeltaChip(metric: metric, a: a, b: b)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .padding(.vertical, 8)
        .hoyiChromeMaterial(photoWallpaper: isPhotoWallpaper)
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    private func compactConsistencyScoreChip(score: Int) -> some View {
        let scoreColor: Color = {
            if score >= 85 { return theme.success }
            if score >= 65 { return theme.preheatAmber }
            return theme.alarm
        }()
        return HStack(spacing: 4) {
            Circle()
                .fill(scoreColor)
                .frame(width: 6, height: 6)
            Text(strings.bi("复现度", "Match"))
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
            Text(verbatim: "\(score)/100")
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(scoreColor)
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(scoreColor.opacity(theme.isDark ? 0.18 : 0.11))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(scoreColor.opacity(theme.isDark ? 0.42 : 0.30), lineWidth: 0.6)
        )
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("comparison_sticky_consistency_badge")
    }

    private func dualShotConsistencyCard(
        report: ShotConsistencyReport,
        compactLandscape: Bool
    ) -> some View {
        ShotConsistencyCardView(
            report: report,
            photoWallpaper: isPhotoWallpaper,
            compactLandscape: compactLandscape,
            accessibilityContainerId: "comparison_consistency_card"
        )
        .hoyiTypeBoundary()
        .padding(8)
        .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
    }

    private func compactDeltaChip(
        metric: ComparisonDifferences.Metric,
        a: ComparisonDifferences.Reading,
        b: ComparisonDifferences.Reading
    ) -> some View {
        let chipColor: Color = {
            switch metric {
            case .pressure: return theme.pressure
            case .water: return theme.water
            case .temperature: return theme.temperature
            case .netWeight: return theme.weight
            }
        }()
        let shortLabel: String = {
            switch metric {
            case .pressure: return strings.bi("峰值压", "Peak P")
            case .water: return strings.bi("注水", "Water")
            case .temperature: return strings.bi("温度", "Temp")
            case .netWeight: return strings.bi("净液重", "Yield")
            }
        }()
        let valueText: String = {
            if let diff = ComparisonDifferences.difference(a, b) {
                if diff.displayUnits == 0 { return "±0" }
                let sign = diff.firstHigher ? "A+" : "B+"
                return "\(sign)\(compactDeltaAmount(metric: metric, units: diff.displayUnits))"
            }
            if case .missing(.netSegments) = a { return strings.bi("参考变化", "Ref Shift") }
            if case .missing(.netSegments) = b { return strings.bi("参考变化", "Ref Shift") }
            return "—"
        }()

        return HStack(spacing: 4) {
            Circle().fill(chipColor).frame(width: 6, height: 6)
            Text(shortLabel)
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
            Text(valueText)
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(differenceColor(a: a, b: b))
                .monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
    }

    private func compactDeltaAmount(metric: ComparisonDifferences.Metric, units: Int64) -> String {
        switch metric {
        case .pressure: return String(format: "%.1fbar", Double(units) / 10.0)
        case .water: return String(format: "%.1fml", Double(units) / 10.0)
        case .temperature: return String(format: "%.1f°C", Double(units) / 10.0)
        case .netWeight: return String(format: "%.1fg", Double(units) / 100.0)
        }
    }

    // MARK: - Selectors & Origin Notice

    private var shotSelectorsCard: some View {
        HoyiGroupedSection(photoWallpaper: isPhotoWallpaper, contentPadding: 12, spacing: 10) {
            selectorRow(
                badge: "A",
                isDashed: false,
                selectedId: shotAId,
                onSelect: { shotAId = $0 }
            )
            HoyiHairlineDivider()
            selectorRow(
                badge: "B",
                isDashed: true,
                selectedId: shotBId,
                onSelect: { shotBId = $0 }
            )
        }
    }

    private func selectorRow(
        badge: String,
        isDashed: Bool,
        selectedId: String?,
        onSelect: @escaping (String) -> Void
    ) -> some View {
        let selectedEntry = selectedId.flatMap { id in store.historyEntries.first { $0.id == id } }
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                strokeSample(dashed: isDashed, color: theme.ink)
                Text(badge)
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
            }
            .frame(width: 44, alignment: .leading)

            Menu {
                ForEach(store.historyEntries, id: \.id) { candidate in
                    Button {
                        onSelect(candidate.id)
                    } label: {
                        Text(optionLabel(for: candidate))
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(selectedEntry.map(optionLabel(for:)) ?? strings("task_comparison_choose_cup"))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(selectedEntry != nil ? theme.ink : theme.muted)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            }
        }
    }

    private func strokeSample(dashed: Bool, color: Color) -> some View {
        Canvas { context, size in
            var path = Path()
            let midY = size.height / 2
            path.move(to: CGPoint(x: 0, y: midY))
            path.addLine(to: CGPoint(x: size.width, y: midY))
            let style = dashed
                ? StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [5, 3])
                : StrokeStyle(lineWidth: 2.4, lineCap: .round)
            context.stroke(path, with: .color(color), style: style)
        }
        .frame(width: 22, height: 10)
    }

    private func originNotice(
        pairA: ExtractionReference.Timeline,
        pairB: ExtractionReference.Timeline,
        invalid: Bool
    ) -> some View {
        let text: String
        if invalid {
            text = strings("task_comparison_no_aligned_samples")
        } else if pairA.observedOrigin || pairB.observedOrigin {
            text = strings("task_comparison_observed_origin")
        } else {
            text = strings("task_comparison_record_origin")
        }
        return HoyiInlineFooterNote(text: text)
            .padding(.horizontal, 4)
    }

    // MARK: - 4-Metric Delta Card

    private func differencesCard(
        entryA: ShotHistoryEntry,
        entryB: ShotHistoryEntry,
        summaryA: [ComparisonDifferences.Metric: ComparisonDifferences.Reading],
        summaryB: [ComparisonDifferences.Metric: ComparisonDifferences.Reading]
    ) -> some View {
        HoyiGroupedSection(
            title: strings("comparison_difference_title"),
            photoWallpaper: isPhotoWallpaper,
            contentPadding: 12,
            spacing: 8
        ) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8)], spacing: 8) {
                ForEach(ComparisonDifferences.Metric.allCases, id: \.self) { metric in
                    let readingA = summaryA[metric] ?? .missing(.noSamples)
                    let readingB = summaryB[metric] ?? .missing(.noSamples)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(differenceMetricLabel(metric))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Text(differenceDescription(metric: metric, a: readingA, b: readingB))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(differenceColor(a: readingA, b: readingB))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                }
            }
        }
    }

    private func scrubControlBar(
        projection: ComparisonChartData?,
        alignedA: [ShotPoint],
        alignedB: [ShotPoint]
    ) -> some View {
        let timeStartMs = Double(projection?.timeStartMs ?? 0)
        let timeEndMs = Double(max(projection?.timeEndMs ?? 30_000, 1_000))
        let hasAligned = !alignedA.isEmpty || !alignedB.isEmpty
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "scope")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(scrubbedTimeMs != nil ? theme.primary : theme.muted)
                if let scrubMs = scrubbedTimeMs {
                    Text(strings.bi(
                        "对齐时刻：\(ChartScrubMath.formatSeconds(scrubMs))",
                        "Aligned: \(ChartScrubMath.formatSeconds(scrubMs))"
                    ))
                    .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: false)
                    .foregroundStyle(theme.ink)
                } else {
                    Text(strings.bi(
                        "拖动时间轴或横向轻滑图表对比各时刻数值",
                        "Drag the timeline or swipe horizontally on a chart to compare"
                    ))
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 4)
                if scrubbedTimeMs != nil {
                    Button {
                        scrubbedTimeMs = nil
                    } label: {
                        Text(strings.bi("清除", "Clear"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                }
            }

            if hasAligned {
                Slider(
                    value: Binding(
                        get: {
                            Double(scrubbedTimeMs ?? projection?.timeStartMs ?? 0)
                        },
                        set: { newValue in
                            let rawMs = Int64(newValue.rounded())
                            let snapped = ChartScrubMath.snapComparisonTime(
                                first: alignedA,
                                second: alignedB,
                                targetMs: rawMs
                            )
                            applyScrubbedTime(snapped ?? rawMs)
                        }
                    ),
                    in: timeStartMs...max(timeEndMs, timeStartMs + 1_000)
                )
                .tint(theme.primary)
                .frame(minHeight: 48)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hoyiSurface(scrubbedTimeMs != nil ? .selectedCard : .card, cornerRadius: theme.cardRadius, photoWallpaper: isPhotoWallpaper)
    }

    // MARK: - Single Metric Comparison Canvas Card

    private func comparisonMetricCard(
        metric: ComparisonMetric,
        series: MetricChartSeries?,
        projection: ComparisonChartData?,
        alignedA: [ShotPoint],
        alignedB: [ShotPoint],
        smoother: any ChartDisplaySmoothingPolicy
    ) -> some View {
        let color = metricColor(metric)
        // Scrub snapshot uses strictly raw, unsmoothed observations.
        let snapshot = scrubbedTimeMs.map {
            ChartScrubMath.buildComparisonSnapshot(series: series, targetMs: $0)
        }
        // Display-only static zero-phase smoothing for curves (`.leverOpening` passes through unmodified).
        let smoothedCurrent: [[ChartValue]] = series?.current.map { seg in
            smoother.smoothStaticSegment(seg, metric: metric.liveMetric, decimate: true)
        } ?? []
        let smoothedReference: [[ChartValue]] = series?.reference.map { seg in
            smoother.smoothStaticSegment(seg, metric: metric.liveMetric, decimate: true)
        } ?? []
        let timeStartMs = projection?.timeStartMs ?? 0
        let timeEndMs = max(projection?.timeEndMs ?? 30_000, 1_000)
        let range = series?.range ?? ChartRange(low: metric.emptyLow, high: metric.emptyHigh)
        let gridColor = theme.hairlineColor
        let mutedColor = theme.muted
        let crosshairColor = theme.ink.opacity(0.55)
        let markersA = alignedStageMarkersA
        let markersB = alignedStageMarkersB
        let markerColorA = theme.pressure.opacity(0.35)
        let markerColorB = theme.weight.opacity(0.35)
        let pillFillColor = theme.isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        let pillInkColor = theme.isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.75)

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 9, height: 9)
                Text(comparisonMetricTitle(metric))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                if let snapshot {
                    HStack(spacing: 8) {
                        Text("A \(ChartScrubMath.formatMetricValue(metric, value: snapshot.first?.value, estimated: snapshot.first?.estimated == true))")
                            .foregroundStyle(theme.ink)
                        Text("B \(ChartScrubMath.formatMetricValue(metric, value: snapshot.second?.value, estimated: snapshot.second?.estimated == true))")
                            .foregroundStyle(theme.muted)
                        if let delta = snapshot.delta {
                            Text("Δ \(ChartScrubMath.formatDelta(metric, delta: delta))")
                                .foregroundStyle(color)
                        } else {
                            Text("Δ —")
                                .foregroundStyle(theme.muted)
                        }
                    }
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                }
            }

            GeometryReader { geo in
                let width = Double(geo.size.width)
                let height = Double(geo.size.height)
                let leftGutter = 46.0
                let rightGutter = 12.0
                let topGutter = 10.0
                let bottomGutter = 22.0
                let plotLeft = leftGutter
                let plotRight = max(width - rightGutter, plotLeft + 1)
                let plotTop = topGutter
                let plotBottom = max(height - bottomGutter, plotTop + 1)

                ZStack {
                    Canvas(rendersAsynchronously: true) { context, size in
                        let plot = CGRect(
                            x: plotLeft,
                            y: plotTop,
                            width: plotRight - plotLeft,
                            height: plotBottom - plotTop
                        )

                        // Subtle dashed horizontal gridlines + baseline
                        for idx in 0...4 {
                            let y = plot.minY + plot.height * CGFloat(idx) / 4.0
                            var grid = Path()
                            grid.move(to: CGPoint(x: plot.minX, y: y))
                            grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                            let style = idx == 4
                                ? StrokeStyle(lineWidth: 0.8)
                                : StrokeStyle(lineWidth: 0.65, dash: [3, 3])
                            context.stroke(grid, with: .color(gridColor), style: style)
                        }

                        // Y-axis ticks
                        let fmt = metric.scrubDecimals == 2 ? "%.1f" : "%.0f"
                        let suffix = metric == .leverOpening ? "%" : ""
                        let topText = "\(String(format: fmt, range.high))\(suffix)"
                        let bottomText = "\(String(format: fmt, range.low))\(suffix)"
                        context.draw(
                            Text(topText).font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.minX - 5, y: plot.minY + 6),
                            anchor: .trailing
                        )
                        context.draw(
                            Text(bottomText).font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.minX - 5, y: plot.maxY - 4),
                            anchor: .trailing
                        )

                        // X-axis ticks
                        let totalSec = Int(timeEndMs / 1_000)
                        context.draw(
                            Text("0s").font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.minX, y: plot.maxY + 12),
                            anchor: .leading
                        )
                        context.draw(
                            Text("\(totalSec / 2)s").font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.midX, y: plot.maxY + 12),
                            anchor: .center
                        )
                        context.draw(
                            Text("\(totalSec)s").font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.maxX, y: plot.maxY + 12),
                            anchor: .trailing
                        )

                        Self.drawStageMarkersOverlay(
                            markersA: markersA,
                            markersB: markersB,
                            markerColorA: markerColorA,
                            markerColorB: markerColorB,
                            pillFillColor: pillFillColor,
                            pillInkColor: pillInkColor,
                            in: &context,
                            plotLeft: plotLeft,
                            plotRight: plotRight,
                            plotTop: plotTop,
                            plotBottom: plotBottom,
                            timeStartMs: timeStartMs,
                            timeEndMs: timeEndMs
                        )

                        if let series {
                            // Shot B dashed reference line (display-only static smoothing)
                            Self.drawSegments(
                                smoothedReference,
                                range: series.range,
                                color: color.opacity(metric == .leverOpening ? 0.60 : 0.85),
                                in: &context,
                                plotLeft: plotLeft,
                                plotRight: plotRight,
                                plotTop: plotTop,
                                plotBottom: plotBottom,
                                timeStartMs: timeStartMs,
                                timeEndMs: timeEndMs,
                                style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round, dash: [6, 4])
                            )
                            // Shot A solid primary line (display-only static smoothing)
                            Self.drawSegments(
                                smoothedCurrent,
                                range: series.range,
                                color: color,
                                in: &context,
                                plotLeft: plotLeft,
                                plotRight: plotRight,
                                plotTop: plotTop,
                                plotBottom: plotBottom,
                                timeStartMs: timeStartMs,
                                timeEndMs: timeEndMs,
                                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                            )
                        }

                        if let scrubMs = scrubbedTimeMs {
                            let x = ChartScrubMath.xForTime(
                                scrubMs,
                                plotLeft: plotLeft,
                                plotRight: plotRight,
                                timeStartMs: timeStartMs,
                                timeEndMs: timeEndMs
                            )
                            var line = Path()
                            line.move(to: CGPoint(x: x, y: plotTop))
                            line.addLine(to: CGPoint(x: x, y: plotBottom))
                            context.stroke(
                                line,
                                with: .color(crosshairColor),
                                style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                            )
                            if let firstPt = snapshot?.first {
                                let y = ChartScrubMath.yForValue(firstPt.value, range: range, plotTop: plotTop, plotBottom: plotBottom)
                                let dot = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                                context.fill(Path(ellipseIn: dot), with: .color(color))
                            }
                            if let secondPt = snapshot?.second {
                                let y = ChartScrubMath.yForValue(secondPt.value, range: range, plotTop: plotTop, plotBottom: plotBottom)
                                let dot = CGRect(x: x - 4, y: y - 4, width: 8, height: 8)
                                context.stroke(Path(ellipseIn: dot), with: .color(color), lineWidth: 2)
                            }
                        }

                        _ = size
                    }

                    if series == nil || (series?.current.isEmpty == true && series?.reference.isEmpty == true) {
                        Text(emptyMetricHint(metric))
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 12)
                    }

                    HorizontalChartScrubOverlay { locationX in
                        let rawMs = ChartScrubMath.timeForX(
                            Double(locationX),
                            plotLeft: plotLeft,
                            plotRight: plotRight,
                            timeStartMs: timeStartMs,
                            timeEndMs: timeEndMs
                        )
                        let snapped = ChartScrubMath.snapComparisonTime(
                            first: alignedA,
                            second: alignedB,
                            targetMs: rawMs
                        )
                        applyScrubbedTime(snapped ?? rawMs)
                    }
                }
            }
            .frame(height: 132)
        }
        .padding(12)
        .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
    }

    nonisolated private static func drawStageMarkersOverlay(
        markersA: [ShotStageMarker],
        markersB: [ShotStageMarker],
        markerColorA: Color,
        markerColorB: Color,
        pillFillColor: Color,
        pillInkColor: Color,
        in context: inout GraphicsContext,
        plotLeft: Double,
        plotRight: Double,
        plotTop: Double,
        plotBottom: Double,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) {
        guard !markersA.isEmpty || !markersB.isEmpty else { return }
        for marker in markersB where marker.elapsedMs > timeStartMs && marker.elapsedMs <= timeEndMs {
            let x = ChartScrubMath.xForTime(
                marker.elapsedMs,
                plotLeft: plotLeft,
                plotRight: plotRight,
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            )
            var line = Path()
            line.move(to: CGPoint(x: x, y: plotTop))
            line.addLine(to: CGPoint(x: x, y: plotBottom))
            context.stroke(
                line,
                with: .color(markerColorB),
                style: StrokeStyle(lineWidth: 1.0, dash: [2, 4])
            )
        }
        for marker in markersA where marker.elapsedMs > timeStartMs && marker.elapsedMs <= timeEndMs {
            let x = ChartScrubMath.xForTime(
                marker.elapsedMs,
                plotLeft: plotLeft,
                plotRight: plotRight,
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            )
            var line = Path()
            line.move(to: CGPoint(x: x, y: plotTop))
            line.addLine(to: CGPoint(x: x, y: plotBottom))
            context.stroke(
                line,
                with: .color(markerColorA),
                style: StrokeStyle(lineWidth: 1.0, dash: [3, 3])
            )
        }
        let placements = ShotStagePillLayout.place(
            markers: markersA,
            plotLeft: plotLeft,
            plotRight: plotRight,
            timeStartMs: timeStartMs,
            timeEndMs: timeEndMs,
            pillWidthPt: 22,
            minGapPt: 4
        )
        for pill in placements {
            let rect = CGRect(
                x: pill.pillLeft,
                y: plotTop + 2,
                width: pill.pillRight - pill.pillLeft,
                height: 14
            )
            context.fill(
                Path(roundedRect: rect, cornerRadius: 7),
                with: .color(pillFillColor)
            )
            context.draw(
                Text(verbatim: pill.label)
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .foregroundStyle(pillInkColor),
                at: CGPoint(x: rect.midX, y: rect.midY),
                anchor: .center
            )
        }
    }

    nonisolated private static func drawSegments(
        _ segments: [[ChartValue]],
        range: ChartRange,
        color: Color,
        in context: inout GraphicsContext,
        plotLeft: Double,
        plotRight: Double,
        plotTop: Double,
        plotBottom: Double,
        timeStartMs: Int64,
        timeEndMs: Int64,
        style: StrokeStyle
    ) {
        for segment in segments where !segment.isEmpty {
            let screenPoints = segment.map { item -> MonotoneCubicPoint in
                let x = ChartScrubMath.xForTime(
                    item.elapsedMs,
                    plotLeft: plotLeft,
                    plotRight: plotRight,
                    timeStartMs: timeStartMs,
                    timeEndMs: timeEndMs
                )
                let y = ChartScrubMath.yForValue(
                    item.value,
                    range: range,
                    plotTop: plotTop,
                    plotBottom: plotBottom
                )
                return MonotoneCubicPoint(x: x, y: y)
            }
            let cubics = MonotoneCubicSpline.cubics(points: screenPoints)
            guard let first = cubics.first else {
                if let solo = screenPoints.first {
                    let r = max(2.0, style.lineWidth)
                    context.fill(
                        Path(ellipseIn: CGRect(x: solo.x - r, y: solo.y - r, width: r * 2, height: r * 2)),
                        with: .color(color)
                    )
                }
                continue
            }
            var path = Path()
            path.move(to: CGPoint(x: first.start.x, y: first.start.y))
            for cubic in cubics {
                path.addCurve(
                    to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                    control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                    control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                )
            }
            context.stroke(path, with: .color(color), style: style)
        }
    }

    // MARK: - Helpers & Localization

    private func infoBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.muted)
            Text(text)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
            Spacer(minLength: 0)
        }
        .padding(12)
        .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
    }

    private func metricColor(_ metric: ComparisonMetric) -> Color {
        switch metric {
        case .pressure:
            return ChartThemeTokens.liveMetricColor(for: .pressure, appearance: theme.appearance).color
        case .water:
            return ChartThemeTokens.liveMetricColor(for: .water, appearance: theme.appearance).color
        case .waterFlow:
            return ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: theme.appearance).color
        case .temperature:
            return ChartThemeTokens.liveMetricColor(for: .temperature, appearance: theme.appearance).color
        case .weight:
            return theme.weight
        case .yield:
            return ChartThemeTokens.liveMetricColor(for: .yield, appearance: theme.appearance).color
        case .leverOpening:
            return ChartThemeTokens.liveMetricColor(for: .leverOpening, appearance: theme.appearance).color
                .opacity(ChartThemeTokens.leverOpeningStrokeOpacity)
        }
    }

    private func comparisonMetricTitle(_ metric: ComparisonMetric) -> String {
        switch metric {
        case .pressure: return strings("task_comparison_pressure")
        case .water: return strings("task_comparison_water")
        case .waterFlow: return strings("task_comparison_water_flow")
        case .temperature: return strings("task_comparison_temperature")
        case .weight: return strings("task_comparison_weight")
        case .yield: return strings("task_comparison_yield")
        case .leverOpening: return strings.format("task_comparison_lever_opening", "%")
        }
    }

    private func emptyMetricHint(_ metric: ComparisonMetric) -> String {
        switch metric {
        case .weight: return strings("task_comparison_no_weight_both")
        case .yield: return strings("task_comparison_no_yield_both")
        case .leverOpening: return strings("task_comparison_no_lever_opening_both")
        case .pressure, .water, .waterFlow, .temperature:
            return strings("task_comparison_no_aligned_samples")
        }
    }

    private func differenceMetricLabel(_ metric: ComparisonDifferences.Metric) -> String {
        switch metric {
        case .pressure: return strings("comparison_difference_peak_pressure")
        case .water: return strings("comparison_difference_last_water")
        case .temperature: return strings("comparison_difference_median_temperature")
        case .netWeight: return strings("comparison_difference_last_net_weight")
        }
    }

    private func differenceDescription(
        metric: ComparisonDifferences.Metric,
        a: ComparisonDifferences.Reading,
        b: ComparisonDifferences.Reading
    ) -> String {
        if let diff = ComparisonDifferences.difference(a, b) {
            if diff.displayUnits == 0 {
                return strings("comparison_difference_equal")
            }
            let formatted = formatDifferenceUnits(metric: metric, units: diff.displayUnits)
            return diff.firstHigher
                ? strings.format("comparison_difference_a_higher", formatted)
                : strings.format("comparison_difference_b_higher", formatted)
        }
        let reasonA = unavailableReasonText(a)
        let reasonB = unavailableReasonText(b)
        return strings.format("comparison_difference_unavailable", reasonA, reasonB)
    }

    private func differenceColor(
        a: ComparisonDifferences.Reading,
        b: ComparisonDifferences.Reading
    ) -> Color {
        if ComparisonDifferences.difference(a, b) != nil {
            return theme.ink
        }
        if case .missing(.netSegments) = a { return theme.preheatAmber }
        if case .missing(.netSegments) = b { return theme.preheatAmber }
        return theme.muted
    }

    private func unavailableReasonText(_ reading: ComparisonDifferences.Reading) -> String {
        switch reading {
        case .value:
            return strings.bi("可用", "Available")
        case .missing(let reason):
            switch reason {
            case .notEnded: return strings("comparison_difference_not_ended")
            case .noSamples: return strings("task_comparison_no_aligned_samples")
            case .noBrewing: return strings("comparison_difference_no_brewing")
            case .waterReset: return strings("comparison_difference_water_reset")
            case .noNetWeight: return strings("comparison_difference_no_net_weight")
            case .estimated: return strings("comparison_difference_estimated")
            case .netSegments: return strings("comparison_difference_net_segments")
            }
        }
    }

    private func formatDifferenceUnits(metric: ComparisonDifferences.Metric, units: Int64) -> String {
        switch metric {
        case .pressure:
            return strings.format("comparison_difference_bar", String(format: "%.1f", Double(units) / 10.0))
        case .water:
            return strings.format("comparison_difference_ml", String(format: "%.1f", Double(units) / 10.0))
        case .temperature:
            return strings.format("comparison_difference_celsius", String(format: "%.1f", Double(units) / 10.0))
        case .netWeight:
            return strings.format("comparison_difference_grams", String(format: "%.2f", Double(units) / 100.0))
        }
    }

    private func shortCurveTitle(for entry: ShotHistoryEntry) -> String {
        store.resolveCurveDisplayName(for: entry.curveId)
            ?? entry.curveId
    }

    private func optionLabel(for entry: ShotHistoryEntry) -> String {
        let curveName = shortCurveTitle(for: entry)
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let timeText = formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))
        return "\(curveName) · \(timeText)"
    }

    private func applyScrubbedTime(_ resolved: Int64, triggerHaptic: Bool = true) {
        guard scrubbedTimeMs != resolved else { return }
        scrubbedTimeMs = resolved
        if triggerHaptic {
            scrubSnapHapticTrigger &+= 1
        }
    }

    private func handlePhasePortraitScrub(
        rawMs: Int64?,
        alignedA: [ShotPoint],
        alignedB: [ShotPoint]
    ) {
        guard let rawMs else {
            if scrubbedTimeMs != nil {
                scrubbedTimeMs = nil
            }
            return
        }
        let snapped = ChartScrubMath.snapComparisonTime(
            first: alignedA,
            second: alignedB,
            targetMs: rawMs
        )
        applyScrubbedTime(snapped ?? rawMs, triggerHaptic: false)
    }

    private func recomputeLabAnalytics() {
        guard let entryA, let entryB else {
            phaseProjectionA = nil
            phaseProjectionB = nil
            dualConsistencyReport = nil
            return
        }

        let pair = alignedPair
        let hasAlignedPoints = !pair.invalid && (!pair.a.points.isEmpty || !pair.b.points.isEmpty)
        if hasAlignedPoints {
            let analysisA = ShotPhysicsDiagnostics.analyze(
                points: pair.a.points,
                curve: store.physicsCurveReference(for: entryA.curveId)
            )
            let analysisB = ShotPhysicsDiagnostics.analyze(
                points: pair.b.points,
                curve: store.physicsCurveReference(for: entryB.curveId)
            )
            phaseProjectionA = ShotPhasePortraitProjection.build(
                points: pair.a.points,
                analysis: analysisA,
                stageMarkers: alignedStageMarkersA
            )
            phaseProjectionB = ShotPhasePortraitProjection.build(
                points: pair.b.points,
                analysis: analysisB,
                stageMarkers: alignedStageMarkersB
            )
        } else {
            phaseProjectionA = nil
            phaseProjectionB = nil
        }

        if !samplesA.isEmpty && !samplesB.isEmpty {
            dualConsistencyReport = store.computeDualShotConsistency(
                primaryEntry: entryA,
                primarySamples: samplesA,
                referenceEntry: entryB,
                referenceSamples: samplesB
            )
        } else if hasAlignedPoints {
            dualConsistencyReport = .insufficientBaseline()
        } else {
            dualConsistencyReport = nil
        }
    }

    private func swapCups() {
        guard let b = shotBId else { return }
        let oldA = samplesA
        let oldB = samplesB
        let oldMarkersA = stageMarkersA
        let oldMarkersB = stageMarkersB
        shotBId = shotAId
        shotAId = b
        samplesA = oldB
        samplesB = oldA
        stageMarkersA = oldMarkersB
        stageMarkersB = oldMarkersA
        scrubbedTimeMs = nil
        recomputeLabAnalytics()
        swapHapticTrigger &+= 1
    }

    private func loadSelectedShots() async {
        let requestedA = shotAId
        let requestedB = shotBId
        isLoading = true
        defer {
            if !Task.isCancelled && shotAId == requestedA && shotBId == requestedB {
                isLoading = false
            }
        }
        scrubbedTimeMs = nil
        async let loadedATask = store.loadShotSamples(shotId: requestedA)
        async let markersATask = store.loadStageMarkers(forShotId: requestedA)
        let loadedB: [ShotPoint]
        let markersB: [ShotStageMarker]
        if let requestedB {
            async let loadedBTask = store.loadShotSamples(shotId: requestedB)
            async let markersBTask = store.loadStageMarkers(forShotId: requestedB)
            (loadedB, markersB) = await (loadedBTask, markersBTask)
            guard !Task.isCancelled, shotAId == requestedA, shotBId == requestedB else { return }
        } else {
            loadedB = []
            markersB = []
        }
        let (loadedA, markersA) = await (loadedATask, markersATask)
        guard !Task.isCancelled, shotAId == requestedA, shotBId == requestedB else { return }
        samplesA = loadedA
        samplesB = loadedB
        stageMarkersA = markersA
        stageMarkersB = markersB
        recomputeLabAnalytics()
    }
}

// MARK: - Full-Width A/B P–Q Phase Portrait Overlay Card

private struct DualShotPhasePortraitCardView: View {
    let projectionA: ShotPhasePortraitProjection
    let projectionB: ShotPhasePortraitProjection
    let isExpanded: Bool
    let photoWallpaper: Bool
    let externalCursorElapsedMs: Int64?
    let onToggleExpanded: () -> Void
    let onScrubElapsedMsChanged: (Int64?) -> Void

    @State private var toggleHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        VStack(alignment: .leading, spacing: isExpanded ? 10 : 0) {
            headerToggleButton.hoyiTypeBoundary()

            if isExpanded {
                ShotPhasePortraitCanvasView(
                    projection: projectionA,
                    referenceProjection: projectionB,
                    primaryLabel: "A",
                    referenceLabel: "B",
                    height: 220,
                    photoWallpaper: photoWallpaper,
                    externalCursorElapsedMs: externalCursorElapsedMs,
                    onScrubElapsedMsChanged: onScrubElapsedMsChanged,
                    accessibilityContainerId: "comparison_pq_card"
                )
                .hoyiTypeBoundary()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: photoWallpaper)
        .hoyiHaptic(.selection, trigger: toggleHapticTrigger)
    }

    private var headerToggleButton: some View {
        Button {
            toggleHapticTrigger &+= 1
            onToggleExpanded()
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("A / B P–Q 相平面叠加", "A / B P–Q Phase Overlay"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    if !isExpanded {
                        Text(strings.bi(
                            "对比 A / B 压力–流速轨迹与等阻力分布",
                            "Compare A / B pressure–flow loops and iso-R trajectories"
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    Text(strings.bi(isExpanded ? "收起" : "展开", isExpanded ? "Hide" : "Show"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(theme.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("comparison_pq_toggle_button")
    }
}

// MARK: - Comparison Curve Selector Sheet (`曲线 N/6` / `N/7`)

private struct ComparisonSeriesSelectorSheet: View {
    let baseMetrics: [ComparisonMetric]
    let visibleBaseMetrics: Set<ComparisonMetric>
    let leverAvailable: Bool
    let leverVisible: Bool
    let colorFor: (ComparisonMetric) -> Color
    let titleFor: (ComparisonMetric) -> String
    let onToggle: (ComparisonMetric) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let canUncheckBase = visibleBaseMetrics.count > 1

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HoyiGroupedSection(
                        title: strings("chart_series_title"),
                        footer: canUncheckBase ? strings("chart_series_hint_compact") : strings("chart_series_keep_one"),
                        photoWallpaper: false,
                        contentPadding: 12,
                        spacing: 8
                    ) {
                        VStack(spacing: 6) {
                            ForEach(baseMetrics, id: \.self) { metric in
                                let isOn = visibleBaseMetrics.contains(metric)
                                let lockedLast = isOn && !canUncheckBase
                                row(metric: metric, isOn: isOn, disabled: lockedLast)
                            }
                            if leverAvailable {
                                HoyiHairlineDivider()
                                    .padding(.vertical, 4)
                                row(metric: .leverOpening, isOn: leverVisible, disabled: false)
                            }
                        }
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .navigationTitle(strings("chart_series_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("chart_series_close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
            }
        }
    }

    private func row(metric: ComparisonMetric, isOn: Bool, disabled: Bool) -> some View {
        Button {
            onToggle(metric)
        } label: {
            HStack(spacing: 10) {
                if metric == .leverOpening {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(colorFor(metric))
                        .frame(width: 14, height: 3.5)
                } else {
                    Circle()
                        .fill(colorFor(metric))
                        .frame(width: 10, height: 10)
                }
                Text(titleFor(metric))
                    .hoyiTypography(.action, weightOverride: isOn ? 700 : 500)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isOn ? theme.primary : theme.muted)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
            .hoyiSurface(isOn ? .selectedCard : .innerCell, cornerRadius: theme.innerCellRadius)
        }
        .buttonStyle(.hoyiRow(cornerRadius: theme.innerCellRadius))
        .disabled(disabled)
        .opacity(disabled ? 0.72 : 1.0)
    }
}
