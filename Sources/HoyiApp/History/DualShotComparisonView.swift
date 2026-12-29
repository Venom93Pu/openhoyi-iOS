import HoyiData
import HoyiPresentation
import HoyiSession
import SwiftUI

/// Dual-shot comparison sheet rendering:
/// - Strictly 5 stacked comparison `Canvas` charts (`ComparisonMetric.allCases`: pressure, water,
///   temperature, weight, yield; never `FLOW`).
/// - Shot A solid stroke vs Shot B dashed stroke with fixed semantic metric colors.
/// - Interactive zero-interpolation scrub bar (`"—"` when unavailable or outside 300ms edge tolerance).
/// - 4-metric delta summary card surfacing `Unavailable.netSegments` and other honest reasons.
struct DualShotComparisonView: View {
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
    @State private var isLoading: Bool = false
    @State private var scrubbedTimeMs: Int64?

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

    private var entryA: ShotHistoryEntry? {
        store.historyEntries.first(where: { $0.id == shotAId }) ?? (shotAId == initialShotA.id ? initialShotA : nil)
    }

    private var entryB: ShotHistoryEntry? {
        guard let shotBId else { return nil }
        return store.historyEntries.first(where: { $0.id == shotBId })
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

    private var chartProjection: ComparisonChartData? {
        let pair = alignedPair
        guard !pair.invalid else { return nil }
        return try? ComparisonChartProjection.build(points: pair.a.points, reference: pair.b.points)
    }

    private var reloadKey: String {
        "\(shotAId)|\(shotBId ?? "none")"
    }

    var body: some View {
        let pair = alignedPair
        let projection = chartProjection
        let summaryA = entryA.map { ComparisonDifferences.summarize(status: $0.status, points: samplesA) } ?? [:]
        let summaryB = entryB.map { ComparisonDifferences.summarize(status: $0.status, points: samplesB) } ?? [:]

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    shotSelectorsCard
                    originNotice(pairA: pair.a, pairB: pair.b, invalid: pair.invalid)

                    if let entryA, let entryB {
                        differencesCard(entryA: entryA, entryB: entryB, summaryA: summaryA, summaryB: summaryB)
                    } else if entryB == nil {
                        infoBanner(strings("history_cup_second_pending"))
                    }

                    scrubControlBar(
                        projection: projection,
                        alignedA: pair.a.points,
                        alignedB: pair.b.points
                    )

                    // Strictly 5 stacked comparison Canvas charts (NEVER FLOW).
                    VStack(spacing: 12) {
                        ForEach(ComparisonMetric.allCases, id: \.self) { metric in
                            let series = projection?.series(for: metric)
                            comparisonMetricCard(
                                metric: metric,
                                series: series,
                                projection: projection,
                                alignedA: pair.a.points,
                                alignedB: pair.b.points
                            )
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("comparison_5_metrics_container")
                }
                .padding(.horizontal, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.top, 16)
                .padding(.bottom, 24)
            }
            .background(isPhotoWallpaper ? theme.page.opacity(0.92) : theme.page)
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
                            Text(strings("task_comparison_swap"))
                        }
                    }
                    .disabled(shotBId == nil)
                    .frame(minWidth: 48, minHeight: 48)
                }
            }
            .task(id: reloadKey) {
                await loadSelectedShots()
            }
        }
    }

    // MARK: - Selectors & Origin Notice

    private var shotSelectorsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            selectorRow(
                badge: "A",
                isDashed: false,
                selectedId: shotAId,
                onSelect: { shotAId = $0 }
            )
            selectorRow(
                badge: "B",
                isDashed: true,
                selectedId: shotBId,
                onSelect: { shotBId = $0 }
            )
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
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
                        .font(.system(size: 12))
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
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
        return HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(theme.muted)
            Text(text)
                .hoyiTypography(.navBottomLabel)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isLoading {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    // MARK: - 4-Metric Delta Card

    private func differencesCard(
        entryA: ShotHistoryEntry,
        entryB: ShotHistoryEntry,
        summaryA: [ComparisonDifferences.Metric: ComparisonDifferences.Reading],
        summaryB: [ComparisonDifferences.Metric: ComparisonDifferences.Reading]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings("comparison_difference_title"))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)

            ForEach(ComparisonDifferences.Metric.allCases, id: \.self) { metric in
                let readingA = summaryA[metric] ?? .missing(.noSamples)
                let readingB = summaryB[metric] ?? .missing(.noSamples)
                VStack(alignment: .leading, spacing: 2) {
                    Text(differenceMetricLabel(metric))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(theme.muted)
                    Text(differenceDescription(metric: metric, a: readingA, b: readingB))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(differenceColor(a: readingA, b: readingB))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(elevatedBackground))
                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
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
                    .foregroundStyle(scrubbedTimeMs != nil ? theme.primary : theme.muted)
                if let scrubMs = scrubbedTimeMs {
                    Text(strings.bi(
                        "对齐时刻：\(ChartScrubMath.formatSeconds(scrubMs))（无插值）",
                        "Aligned: \(ChartScrubMath.formatSeconds(scrubMs)) (no interpolation)"
                    ))
                    .hoyiTypography(.auxiliary, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                } else {
                    Text(strings.bi(
                        "拖动时间轴或横向轻滑图表对比时刻（无插值）",
                        "Drag the timeline or swipe horizontally on a chart to inspect (no interpolation)"
                    ))
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 4)
                if scrubbedTimeMs != nil {
                    Button {
                        scrubbedTimeMs = nil
                    } label: {
                        Text(strings.bi("清除", "Clear"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700)
                            .foregroundStyle(theme.primary)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            .background(Capsule().fill(elevatedBackground))
                            .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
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
                            scrubbedTimeMs = snapped ?? rawMs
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
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
        .overlay(
            RoundedRectangle(cornerRadius: theme.controlRadius)
                .stroke(scrubbedTimeMs != nil ? theme.primary.opacity(0.45) : theme.border, lineWidth: 1)
        )
    }

    // MARK: - Single Metric Comparison Canvas Card (Strictly 5 Cards Total)

    private func comparisonMetricCard(
        metric: ComparisonMetric,
        series: MetricChartSeries?,
        projection: ComparisonChartData?,
        alignedA: [ShotPoint],
        alignedB: [ShotPoint]
    ) -> some View {
        let color = metricColor(metric)
        let snapshot = scrubbedTimeMs.map {
            ChartScrubMath.buildComparisonSnapshot(series: series, targetMs: $0)
        }
        let timeStartMs = projection?.timeStartMs ?? 0
        let timeEndMs = max(projection?.timeEndMs ?? 30_000, 1_000)
        let range = series?.range ?? ChartRange(low: metric.emptyLow, high: metric.emptyHigh)
        let borderColor = theme.border
        let mutedColor = theme.muted
        let crosshairColor = theme.ink.opacity(0.55)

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
                    .hoyiTypography(.navBottomLabel, weightOverride: 500)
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

                        // Horizontal gridlines (4 divisions)
                        for idx in 0...4 {
                            let y = plot.minY + plot.height * CGFloat(idx) / 4.0
                            var grid = Path()
                            grid.move(to: CGPoint(x: plot.minX, y: y))
                            grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                            context.stroke(grid, with: .color(borderColor), lineWidth: 0.75)
                        }
                        context.stroke(Path(plot), with: .color(borderColor), lineWidth: 1)

                        // Y-axis ticks
                        let fmt = metric.scrubDecimals == 2 ? "%.1f" : "%.0f"
                        let topText = String(format: fmt, range.high)
                        let bottomText = String(format: fmt, range.low)
                        context.draw(
                            Text(topText).font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.minX - 4, y: plot.minY + 6),
                            anchor: .trailing
                        )
                        context.draw(
                            Text(bottomText).font(.system(size: 10, weight: .medium)).foregroundStyle(mutedColor),
                            at: CGPoint(x: plot.minX - 4, y: plot.maxY - 4),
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

                        if let series {
                            // Shot B dashed reference line
                            Self.drawSegments(
                                series.reference,
                                range: series.range,
                                color: color.opacity(0.85),
                                in: &context,
                                plotLeft: plotLeft,
                                plotRight: plotRight,
                                plotTop: plotTop,
                                plotBottom: plotBottom,
                                timeStartMs: timeStartMs,
                                timeEndMs: timeEndMs,
                                style: StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round, dash: [6, 4])
                            )
                            // Shot A solid primary line
                            Self.drawSegments(
                                series.current,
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
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 12)
                    }
                }
                .contentShape(Rectangle())
                // Simultaneous horizontal-intent drag lets vertical ScrollView scroll unimpeded
                // while still allowing direct horizontal chart scrubbing.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            let dx = abs(value.translation.width)
                            let dy = abs(value.translation.height)
                            guard dx > dy * 1.2 else { return }
                            let rawMs = ChartScrubMath.timeForX(
                                Double(value.location.x),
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
                            scrubbedTimeMs = snapped ?? rawMs
                        }
                )
            }
            .frame(height: 126)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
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
            var path = Path()
            for (idx, item) in segment.enumerated() {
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
                let pt = CGPoint(x: x, y: y)
                if idx == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
            context.stroke(path, with: .color(color), style: style)
        }
    }

    // MARK: - Helpers & Localization

    private func infoBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(theme.muted)
            Text(text)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }

    private func metricColor(_ metric: ComparisonMetric) -> Color {
        switch metric {
        case .pressure: return theme.pressure
        case .water: return theme.water
        case .temperature: return theme.temperature
        case .weight: return theme.weight
        case .yield: return ShareCardPalette.of(theme.isDark ? .obsidian : .porcelain).yieldMetric.color
        }
    }

    private func comparisonMetricTitle(_ metric: ComparisonMetric) -> String {
        switch metric {
        case .pressure: return strings("task_comparison_pressure")
        case .water: return strings("task_comparison_water")
        case .temperature: return strings("task_comparison_temperature")
        case .weight: return strings("task_comparison_weight")
        case .yield: return strings("task_comparison_yield")
        }
    }

    private func emptyMetricHint(_ metric: ComparisonMetric) -> String {
        switch metric {
        case .weight: return strings("task_comparison_no_weight_both")
        case .yield: return strings("task_comparison_no_yield_both")
        case .pressure, .water, .temperature: return strings("task_comparison_no_aligned_samples")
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

    private func optionLabel(for entry: ShotHistoryEntry) -> String {
        let curveName = store.factoryCurveCatalog?.curve(id: entry.curveId)?.name
            ?? store.allCurveLibraryItems.first(where: { $0.id == entry.curveId })?.name
            ?? entry.curveId
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let timeText = formatter.string(from: Date(timeIntervalSince1970: Double(entry.startedAtMs) / 1_000.0))
        return "\(curveName) · \(timeText)"
    }

    private func swapCups() {
        guard let b = shotBId else { return }
        let oldA = samplesA
        let oldB = samplesB
        shotBId = shotAId
        shotAId = b
        samplesA = oldB
        samplesB = oldA
        scrubbedTimeMs = nil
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
        let loadedB: [ShotPoint]
        if let requestedB {
            loadedB = await store.loadShotSamples(shotId: requestedB)
            guard !Task.isCancelled, shotAId == requestedA, shotBId == requestedB else { return }
        } else {
            loadedB = []
        }
        let loadedA = await loadedATask
        guard !Task.isCancelled, shotAId == requestedA, shotBId == requestedB else { return }
        samplesA = loadedA
        samplesB = loadedB
    }
}
