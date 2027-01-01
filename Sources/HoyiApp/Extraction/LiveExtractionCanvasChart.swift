import HoyiData
import HoyiPresentation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Unified 60fps SwiftUI `Canvas` multi-curve chart for both live extraction and historical replay:
/// - 6 user-selectable curves (`PRESSURE` bar, `TEMPERATURE` °C, `WATER_FLOW` cyan mL/s, `FLOW` green g/s,
///   `YIELD` g, `WATER` mL) + dynamic 7th monochrome `LEVER_OPENING` (`#1C1C21`/`#EEEEF4` 88%, no Y axis,
///   no area fill, right-edge dot halo + `180ms` ease-out pill `拨杆 XX%`).
/// - Shared right-hand flow axis (`SharedFlowAxis`, fixed `0–5` step `1`, dual-color header dots with 0 extra
///   columns, dual-flow focus cycle & non-focused area suppression).
/// - `曲线 N/6` (`N/7` when left-lever data is present) selector sheet.
/// - Plugs into Settings-toggleable `#378` `ChartDisplaySmoothingPolicy` (causal 1€ live / 0ms zero-phase
///   static; `.leverOpening` strictly exempt; raw readings and storage never mutated).
struct LiveExtractionCanvasChart: View {
    let points: [ShotPoint]
    let axisMode: TaskChartAxisMode
    let seriesSelection: ChartSeriesSelection.State
    let smoothingPolicy: any ChartDisplaySmoothingPolicy
    var leverAvailable: Bool = false
    var liveLeverOpeningPercent: Int? = nil
    var targetWaterFlowMlPerSecond: Double? = nil
    var targetLiquidWeightGrams: Double? = nil
    var stageMarkers: [ShotStageMarker] = []
    var isLiveMode: Bool = true
    var scrubEnabled: Bool = true
    var height: CGFloat = 260
    var photoWallpaper: Bool = false
    var focusedFlowMetric: LiveChartMetric? = nil
    var ghostTrack: GhostShotTrack? = nil
    var ghostEnabled: Bool = false
    var onToggleGhost: (() -> Void)? = nil
    var onOpenGhostPicker: (() -> Void)? = nil
    var physicsOverlay: ShotPhysicsOverlayProjection? = nil
    var externalCursorElapsedMs: Int64? = nil
    var onScrubElapsedMsChanged: ((Int64?) -> Void)? = nil
    var onCycleDualFlowFocus: (() -> Void)? = nil
    var onToggleMetric: (LiveChartMetric) -> Void

    @State private var focusedMetric: LiveChartMetric = .pressure
    @State private var showSeriesSelector: Bool = false
    @State private var internalDualFlowFocus: LiveChartMetric? = nil
    @State private var hapticTrigger: Int = 0
    @State private var scrubbedPointIndex: Int? = nil
    @State private var isUserActivelyScrubbing: Bool = false
    @State private var scrubHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var activeDualFlowFocus: LiveChartMetric? {
        onCycleDualFlowFocus != nil ? focusedFlowMetric : internalDualFlowFocus
    }

    private var effectiveVisible: Set<LiveChartMetric> {
        seriesSelection.effectiveVisible(leverAvailable: leverAvailable)
    }

    private var visibleStandardMetrics: [LiveChartMetric] {
        LiveChartMetric.selectableLiveMetrics.filter { effectiveVisible.contains($0) }
    }

    private var resolvedFocusedMetric: LiveChartMetric {
        if effectiveVisible.contains(focusedMetric), focusedMetric.ownsPhysicalYAxis {
            return focusedMetric
        }
        return visibleStandardMetrics.first ?? .pressure
    }

    private struct PointsIdentity: Equatable {
        let count: Int
        let firstElapsedMs: Int64?
        let lastElapsedMs: Int64?
        let lastPressureTenthsBar: Int?
    }

    private var pointsIdentity: PointsIdentity {
        PointsIdentity(
            count: points.count,
            firstElapsedMs: points.first?.elapsedMs,
            lastElapsedMs: points.last?.elapsedMs,
            lastPressureTenthsBar: points.last?.pressureTenthsBar
        )
    }

    var body: some View {
        let prepared = Self.buildRenderModel(
            points: points,
            effectiveVisible: effectiveVisible,
            leverAvailable: leverAvailable,
            liveLeverOpeningPercent: liveLeverOpeningPercent,
            isLiveMode: isLiveMode,
            smoothingPolicy: smoothingPolicy
        )
        let chartTokens = ChartThemeTokens.resolve(theme.appearance)
        let flowMode = SharedFlowAxis.mode(
            data: prepared.visibleData,
            historicalSnapshot: !isLiveMode
        )
        let axisColumns = SharedFlowAxis.axisColumns(
            data: prepared.visibleData,
            historicalSnapshot: !isLiveMode
        )
        let fraction = seriesSelection.selectorFraction(leverAvailable: leverAvailable)
        let suppressDualFlowFill = SharedFlowAxis.shouldSuppressDualFlowAreaFill(
            mode: flowMode,
            focusedMetric: activeDualFlowFocus
        )
        let isScrubInteractive = !isLiveMode && scrubEnabled && !prepared.rawPoints.isEmpty
        let plotInsets = Self.plotInsets(axisMode: axisMode, axisColumns: axisColumns)
        let userScrubSnapshot: SingleShotScrubSnapshot? = isScrubInteractive
            ? scrubbedPointIndex.flatMap { idx in
                SingleShotScrubProjection.snapshot(
                    at: idx,
                    in: prepared.rawPoints,
                    visibleMetrics: effectiveVisible,
                    leverAvailable: leverAvailable,
                    timeStartMs: prepared.timeStartMs,
                    timeEndMs: prepared.timeEndMs
                )
            }
            : nil
        let externalScrubSnapshot: SingleShotScrubSnapshot? = {
            guard isScrubInteractive,
                  userScrubSnapshot == nil,
                  let externalCursorElapsedMs else {
                return nil
            }
            return SingleShotScrubProjection.snap(
                rawTimeMs: externalCursorElapsedMs,
                in: prepared.rawPoints,
                visibleMetrics: effectiveVisible,
                leverAvailable: leverAvailable,
                timeStartMs: prepared.timeStartMs,
                timeEndMs: prepared.timeEndMs
            )
        }()
        let activeScrubSnapshot: SingleShotScrubSnapshot? = userScrubSnapshot ?? externalScrubSnapshot

        VStack(alignment: .leading, spacing: 8) {
            ChartHeaderControlsView(
                axisMode: axisMode,
                visibleStandardMetrics: visibleStandardMetrics,
                leverAvailable: leverAvailable,
                leverVisible: effectiveVisible.contains(.leverOpening),
                fraction: fraction,
                flowMode: flowMode,
                focusedScaleMetric: resolvedFocusedMetric,
                focusedFlowMetric: activeDualFlowFocus,
                ghostEnabled: ghostEnabled,
                hasGhostControl: isLiveMode && onToggleGhost != nil,
                ghostHasTrack: ghostTrack != nil && !(ghostTrack?.isEmpty ?? true),
                onToggleGhost: onToggleGhost,
                onOpenGhostPicker: onOpenGhostPicker,
                onSelectFocusedScaleMetric: { metric in
                    focusedMetric = metric
                    hapticTrigger &+= 1
                },
                onTapDualFlowFocus: {
                    if let onCycleDualFlowFocus {
                        onCycleDualFlowFocus()
                    } else {
                        internalDualFlowFocus = SharedFlowAxis.nextDualFocus(internalDualFlowFocus)
                    }
                    hapticTrigger &+= 1
                },
                onOpenSelector: {
                    showSeriesSelector = true
                    hapticTrigger &+= 1
                }
            )
            .hoyiTypeBoundary()

            if isLiveMode && ghostEnabled, let onOpenGhostPicker {
                GhostTrackStatusStrip(
                    ghostTrack: ghostTrack,
                    onOpenPicker: onOpenGhostPicker
                )
                .hoyiTypeBoundary()
            }

            ZStack(alignment: .topLeading) {
                LiveMultiCurveCanvasPlot(
                    model: prepared,
                    axisMode: axisMode,
                    focusedScaleMetric: resolvedFocusedMetric,
                    focusedFlowMetric: activeDualFlowFocus,
                    flowMode: flowMode,
                    axisColumns: axisColumns,
                    suppressDualFlowFill: suppressDualFlowFill,
                    targetWaterFlowMlPerSecond: targetWaterFlowMlPerSecond,
                    targetLiquidWeightGrams: targetLiquidWeightGrams,
                    stageMarkers: stageMarkers,
                    ghostTrack: (isLiveMode && ghostEnabled) ? ghostTrack : nil,
                    physicsOverlay: !isLiveMode ? physicsOverlay : nil,
                    chartTokens: chartTokens,
                    appearance: theme.appearance,
                    mutedColor: theme.muted
                )

                // 180ms eased monochrome left-lever opening follow pill (`拨杆 XX%`)
                if leverAvailable,
                   effectiveVisible.contains(.leverOpening),
                   activeScrubSnapshot == nil,
                   let leverPct = prepared.latestLeverPercent
                {
                    LeverOpeningFollowPillOverlay(
                        percent: leverPct,
                        plotInsets: plotInsets,
                        isDark: theme.isDark
                    )
                    .allowsHitTesting(false)
                }

                // Historical single-shot raw probe overlay (strictly inactive during live extraction)
                if isScrubInteractive {
                    SingleShotScrubPlotOverlay(
                        rawPoints: prepared.rawPoints,
                        timeStartMs: prepared.timeStartMs,
                        timeEndMs: prepared.timeEndMs,
                        plotInsets: plotInsets,
                        axisMode: axisMode,
                        focusedScaleMetric: resolvedFocusedMetric,
                        effectiveVisible: effectiveVisible,
                        leverAvailable: leverAvailable,
                        activeSnapshot: activeScrubSnapshot,
                        chartTokens: chartTokens,
                        onSelectPointIndex: { newIndex in
                            isUserActivelyScrubbing = true
                            if scrubbedPointIndex != newIndex {
                                scrubbedPointIndex = newIndex
                                scrubHapticTrigger &+= 1
                            }
                            if prepared.rawPoints.indices.contains(newIndex) {
                                onScrubElapsedMsChanged?(prepared.rawPoints[newIndex].elapsedMs)
                            }
                        },
                        onScrubEnd: {
                            isUserActivelyScrubbing = false
                        }
                    )
                    .hoyiTypeBoundary()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                    .fill(
                        photoWallpaper
                            ? chartTokens.livePlotCanvas.color.opacity(0.92)
                            : chartTokens.livePlotCanvas.color
                    )
            )
            .overlay {
                if let frameHex = chartTokens.livePlotFrame {
                    RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                        .strokeBorder(frameHex.color, lineWidth: 0.75)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous))

            if isScrubInteractive {
                SingleShotScrubControlBar(
                    activeSnapshot: activeScrubSnapshot,
                    photoWallpaper: photoWallpaper,
                    onClear: {
                        scrubbedPointIndex = nil
                        isUserActivelyScrubbing = false
                        onScrubElapsedMsChanged?(nil)
                        hapticTrigger &+= 1
                    }
                )
                .onChange(of: pointsIdentity) { _, _ in
                    if scrubbedPointIndex != nil {
                        scrubbedPointIndex = nil
                    }
                    isUserActivelyScrubbing = false
                }
                .onChange(of: externalCursorElapsedMs) { _, newCursor in
                    // Yield stationary scrub readout to active external playback without hijacking touch drag.
                    if newCursor != nil && !isUserActivelyScrubbing && scrubbedPointIndex != nil {
                        scrubbedPointIndex = nil
                    }
                }
                .onDisappear {
                    if scrubbedPointIndex != nil {
                        scrubbedPointIndex = nil
                    }
                    isUserActivelyScrubbing = false
                }
                .hoyiHaptic(.selection, trigger: scrubHapticTrigger)
                .hoyiTypeBoundary()
            }
        }
        .hoyiHaptic(.selection, trigger: hapticTrigger)
        .sheet(isPresented: $showSeriesSelector) {
            ChartSeriesSelectorSheet(
                selection: seriesSelection,
                leverAvailable: leverAvailable,
                onToggle: { metric in
                    onToggleMetric(metric)
                }
            )
            .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
    }

    // MARK: - Plot Geometry & Data Projection

    struct PlotInsets: Equatable, Sendable {
        let left: CGFloat
        let right: CGFloat
        let top: CGFloat
        let bottom: CGFloat
    }

    nonisolated static func plotInsets(
        axisMode: TaskChartAxisMode,
        axisColumns: SharedFlowAxis.AxisColumns
    ) -> PlotInsets {
        if axisMode == .focusedScale {
            return PlotInsets(left: 42, right: 16, top: 18, bottom: 22)
        }
        let leftCount = max(1, min(axisColumns.left.count, 2))
        let rightCount = max(1, min(axisColumns.right.count, 3))
        let leftGutter: CGFloat = leftCount >= 2 ? 66 : 40
        let rightGutter: CGFloat = rightCount >= 3 ? 92 : (rightCount == 2 ? 64 : 42)
        return PlotInsets(left: leftGutter, right: rightGutter, top: 20, bottom: 22)
    }

    struct RenderSeries: Equatable, Sendable {
        let metric: LiveChartMetric
        let segments: [[ChartValue]]
        let range: ChartRange
        let step: Double
    }

    struct RenderModel: Equatable, Sendable {
        let visibleData: LiveChartData
        let renderedSeries: [RenderSeries]
        let rawPoints: [ShotPoint]
        let timeStartMs: Int64
        let timeEndMs: Int64
        let latestLeverPercent: Int?
    }

    nonisolated static func buildRenderModel(
        points: [ShotPoint],
        effectiveVisible: Set<LiveChartMetric>,
        leverAvailable: Bool,
        liveLeverOpeningPercent: Int?,
        isLiveMode: Bool,
        smoothingPolicy: any ChartDisplaySmoothingPolicy
    ) -> RenderModel {
        let sortedPoints: [ShotPoint]
        if isStrictlyIncreasing(points) {
            sortedPoints = points
        } else {
            var dedup: [ShotPoint] = []
            dedup.reserveCapacity(points.count)
            for p in points.sorted(by: { $0.elapsedMs < $1.elapsedMs }) where p.elapsedMs >= 0 {
                if let last = dedup.last, last.elapsedMs == p.elapsedMs {
                    dedup[dedup.count - 1] = p
                } else {
                    dedup.append(p)
                }
            }
            sortedPoints = dedup
        }

        if isLiveMode {
            let built = (try? LiveChartProjection.build(
                points: sortedPoints,
                livePauseBaseline: true,
                liveFlow: true,
                includeLiveWeight: true,
                fixedLiveAxes: true,
                includeWaterFlow: true,
                visibleLiveMetrics: effectiveVisible,
                includeLeverOpening: leverAvailable,
                leverOpeningProvider: { $0.chartLeverOpeningPercent },
                smoothingPolicy: smoothingPolicy
            )) ?? LiveChartData(series: [], observedThroughMs: nil, timeEndMs: 40_000)

            var seriesList = built.series
            // If `.yield` is selected and live shots populate raw scale weight without beverage sidecar,
            // fall back cleanly to raw scale weight segments (strictly zero interpolation across gaps).
            if effectiveVisible.contains(.yield) {
                let hasYield = seriesList.contains { $0.metric == .yield && !$0.current.isEmpty }
                if !hasYield {
                    let fallbackWeightSegs = extractSegments(
                        points: sortedPoints,
                        metric: .weight,
                        maxGapMs: LiveChartProjection.maxGapMs
                    )
                    let axis = FixedChartAxes.axis(for: .yield)
                    seriesList.removeAll { $0.metric == .yield }
                    seriesList.append(
                        LiveMetricChartSeries(
                            metric: .yield,
                            current: fallbackWeightSegs,
                            reference: [],
                            range: axis.range,
                            step: axis.step
                        )
                    )
                }
            }

            // Ensure placeholder series exist for visible metrics even before first telemetry frame arrives
            // so axes render deterministically at idle.
            for metric in LiveChartMetric.selectableLiveMetrics where effectiveVisible.contains(metric) {
                if !seriesList.contains(where: { $0.metric == metric }) {
                    let axis = FixedChartAxes.axis(for: metric)
                    seriesList.append(
                        LiveMetricChartSeries(
                            metric: metric,
                            current: [],
                            reference: [],
                            range: axis.range,
                            step: axis.step
                        )
                    )
                }
            }

            let augmented = LiveChartData(
                series: seriesList,
                observedThroughMs: built.observedThroughMs,
                timeEndMs: built.timeEndMs,
                waterResetsMs: built.waterResetsMs,
                referenceWaterResetsMs: built.referenceWaterResetsMs,
                pauseBaselineMs: built.pauseBaselineMs,
                timeStartMs: built.timeStartMs,
                nonBrewingBreakMs: built.nonBrewingBreakMs,
                referenceNonBrewingBreakMs: built.referenceNonBrewingBreakMs
            )
            let visibleData = SharedFlowAxis.filterVisible(
                data: augmented,
                visibleMetrics: effectiveVisible,
                liveChart: true
            )

            let rendered: [RenderSeries] = visibleData.series.map { item in
                let finalSegments: [[ChartValue]]
                if item.metric == .leverOpening {
                    // Strictly exempt from 1€ / Gaussian / gap bridging.
                    finalSegments = item.current
                } else {
                    let bridged: [[ChartValue]]
                    switch item.metric {
                    case .pressure, .flow, .waterFlow, .temperature:
                        bridged = smoothingPolicy.bridgeShortDisplayGaps(
                            item.current,
                            nonBrewingBreakMs: visibleData.nonBrewingBreakMs
                        )
                    case .water, .weight, .yield, .leverOpening:
                        bridged = item.current
                    }
                    finalSegments = bridged.map { seg in
                        smoothingPolicy.prepareLiveRenderSegment(
                            seg,
                            metric: item.metric,
                            pauseBaselineMs: visibleData.pauseBaselineMs
                        )
                    }
                }
                return RenderSeries(
                    metric: item.metric,
                    segments: finalSegments,
                    range: item.range,
                    step: item.step
                )
            }

            let latestLever: Int? = {
                if let live = liveLeverOpeningPercent, (0...100).contains(live) {
                    return live
                }
                if let lastVal = visibleData.series(for: .leverOpening)?.current.last?.last?.value {
                    return min(max(Int(lastVal.rounded()), 0), 100)
                }
                return nil
            }()

            return RenderModel(
                visibleData: visibleData,
                renderedSeries: rendered,
                rawPoints: [],
                timeStartMs: visibleData.timeStartMs,
                timeEndMs: max(visibleData.timeEndMs, 10_000),
                latestLeverPercent: latestLever
            )
        } else {
            // Historical static replay: zero-phase Gaussian + Hampel + extrema-preserving RDP via smoothingPolicy.
            let maxElapsed = sortedPoints.last?.elapsedMs ?? 0
            let timeEndMs = ChartAxisScale.timeAxis(
                timeEndMs: max(10_000, maxElapsed),
                roundUp: true
            ).endMs

            let cupFlowValues = effectiveVisible.contains(.flow)
                ? smoothingPolicy.liveCupFlow(sortedPoints)
                : []
            let nonBrewingBreaks = LiveChartProjection.nonBrewingBreaks(in: sortedPoints)

            var seriesList: [LiveMetricChartSeries] = []
            var rendered: [RenderSeries] = []

            let orderedMetrics: [LiveChartMetric] = LiveChartMetric.selectableLiveMetrics
                + (leverAvailable ? [.leverOpening] : [])

            for metric in orderedMetrics where effectiveVisible.contains(metric) {
                let rawSegments: [[ChartValue]]
                if metric == .flow {
                    rawSegments = segmentsFromDerivedValues(
                        points: sortedPoints,
                        values: cupFlowValues,
                        maxGapMs: LiveChartProjection.maxGapMs
                    )
                } else if metric == .yield {
                    let beverageSegs = extractSegments(
                        points: sortedPoints,
                        metric: .yield,
                        maxGapMs: LiveChartProjection.maxGapMs
                    )
                    rawSegments = beverageSegs.isEmpty
                        ? extractSegments(points: sortedPoints, metric: .weight, maxGapMs: LiveChartProjection.maxGapMs)
                        : beverageSegs
                } else {
                    rawSegments = extractSegments(
                        points: sortedPoints,
                        metric: metric,
                        maxGapMs: LiveChartProjection.maxGapMs
                    )
                }

                let axis = FixedChartAxes.axis(for: metric)
                seriesList.append(
                    LiveMetricChartSeries(
                        metric: metric,
                        current: rawSegments,
                        reference: [],
                        range: axis.range,
                        step: axis.step
                    )
                )

                let smoothedSegments: [[ChartValue]]
                if metric == .leverOpening {
                    smoothedSegments = rawSegments
                } else {
                    smoothedSegments = rawSegments.map { seg in
                        smoothingPolicy.smoothStaticSegment(seg, metric: metric, decimate: true)
                    }
                }
                rendered.append(
                    RenderSeries(
                        metric: metric,
                        segments: smoothedSegments,
                        range: axis.range,
                        step: axis.step
                    )
                )
            }

            let visibleData = LiveChartData(
                series: seriesList,
                observedThroughMs: sortedPoints.last?.elapsedMs,
                timeEndMs: timeEndMs,
                nonBrewingBreakMs: nonBrewingBreaks
            )

            let latestLever: Int? = visibleData.series(for: .leverOpening)?.current.last?.last.map {
                min(max(Int($0.value.rounded()), 0), 100)
            }

            return RenderModel(
                visibleData: visibleData,
                renderedSeries: rendered,
                rawPoints: sortedPoints,
                timeStartMs: 0,
                timeEndMs: timeEndMs,
                latestLeverPercent: latestLever
            )
        }
    }

    private nonisolated static func isStrictlyIncreasing(_ points: [ShotPoint]) -> Bool {
        guard points.allSatisfy({ $0.elapsedMs >= 0 }) else { return false }
        for i in points.indices.dropFirst() where points[i].elapsedMs <= points[i - 1].elapsedMs {
            return false
        }
        return true
    }

    private nonisolated static func segmentsFromDerivedValues(
        points: [ShotPoint],
        values: [Double?],
        maxGapMs: Int64
    ) -> [[ChartValue]] {
        var result: [[ChartValue]] = []
        var active: [ChartValue] = []
        var prevMs: Int64?

        for (idx, point) in points.enumerated() {
            guard idx < values.count, let val = values[idx], val.isFinite else {
                if !active.isEmpty {
                    result.append(active)
                    active.removeAll(keepingCapacity: true)
                }
                prevMs = nil
                continue
            }
            if let prior = prevMs, point.elapsedMs - prior > maxGapMs {
                if !active.isEmpty {
                    result.append(active)
                    active.removeAll(keepingCapacity: true)
                }
            }
            active.append(ChartValue(elapsedMs: point.elapsedMs, value: val))
            prevMs = point.elapsedMs
        }
        if !active.isEmpty {
            result.append(active)
        }
        return result
    }

    private nonisolated static func extractSegments(
        points: [ShotPoint],
        metric: LiveChartMetric,
        maxGapMs: Int64
    ) -> [[ChartValue]] {
        var result: [[ChartValue]] = []
        var active: [ChartValue] = []
        var previous: ShotPoint?

        for point in points {
            let value: Double?
            switch metric {
            case .pressure:
                value = point.chartPressureBar
            case .water:
                value = Double(point.waterTenthsMl) / 10.0
            case .waterFlow:
                value = point.chartWaterFlowMlPerSecond
            case .temperature:
                value = point.displayTemperatureC
            case .weight:
                value = point.weightHundredthsGram.map { Double($0) / 100.0 }
            case .yield:
                value = point.beverageHundredthsGram.map { Double($0) / 100.0 }
            case .leverOpening:
                value = point.chartLeverOpeningPercent
            case .flow:
                value = nil
            }

            guard let value, value.isFinite else {
                if !active.isEmpty {
                    result.append(active)
                    active.removeAll(keepingCapacity: true)
                }
                previous = point
                continue
            }

            if let prior = previous {
                let brokeGap = point.elapsedMs - prior.elapsedMs > maxGapMs
                let brokeWaterReset = metric == .water && point.waterTenthsMl < prior.waterTenthsMl
                let brokeYieldSeg = metric == .yield && point.beverageSegmentId != prior.beverageSegmentId
                if brokeGap || brokeWaterReset || brokeYieldSeg {
                    if !active.isEmpty {
                        result.append(active)
                        active.removeAll(keepingCapacity: true)
                    }
                }
            }

            let estimated = metric == .yield && point.beverageSource == .estimated
            active.append(ChartValue(elapsedMs: point.elapsedMs, value: value, estimated: estimated))
            previous = point
        }

        if !active.isEmpty {
            result.append(active)
        }
        return result
    }
}

// MARK: - Chart Header Legend & `曲线 N/6` (N/7) Selector Bar

private struct ChartHeaderControlsView: View {
    let axisMode: TaskChartAxisMode
    let visibleStandardMetrics: [LiveChartMetric]
    let leverAvailable: Bool
    let leverVisible: Bool
    let fraction: (visible: Int, total: Int)
    let flowMode: SharedFlowAxis.Mode
    let focusedScaleMetric: LiveChartMetric
    let focusedFlowMetric: LiveChartMetric?
    let ghostEnabled: Bool
    let hasGhostControl: Bool
    let ghostHasTrack: Bool
    let onToggleGhost: (() -> Void)?
    let onOpenGhostPicker: (() -> Void)?
    let onSelectFocusedScaleMetric: (LiveChartMetric) -> Void
    let onTapDualFlowFocus: () -> Void
    let onOpenSelector: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: axisMode == .focusedScale ? 6 : 10) {
                    if axisMode == .focusedScale {
                        ForEach(visibleStandardMetrics) { metric in
                            let selected = focusedScaleMetric == metric
                            let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: theme.appearance).color
                            Button {
                                onSelectFocusedScaleMetric(metric)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(selected ? theme.onPrimary : color)
                                        .frame(width: 7, height: 7)
                                    Text(Self.metricShortLabel(metric, strings: strings))
                                        .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                                }
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                            }
                            .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        }
                    } else {
                        ForEach(visibleStandardMetrics) { metric in
                            if flowMode == .dual && (metric == .waterFlow || metric == .flow) {
                                if metric == .waterFlow {
                                    dualFlowLegendButton
                                }
                            } else {
                                legendDotItem(metric: metric)
                            }
                        }
                        if leverAvailable && leverVisible {
                            legendDotItem(metric: .leverOpening)
                        }
                    }
                }
            }

            if hasGhostControl, let onToggleGhost {
                Button(action: onToggleGhost) {
                    HStack(spacing: 4) {
                        Image(systemName: ghostEnabled ? "square.stack.3d.down.right.fill" : "square.stack.3d.down.right")
                            .font(.system(size: 11, weight: .semibold))
                        Text(strings.bi("参考轨", "Ghost"))
                            .hoyiTypography(.caption, weightOverride: ghostEnabled ? 700 : 550, singleLine: true)
                    }
                    .foregroundStyle(ghostEnabled ? theme.onPrimary : theme.ink)
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(Capsule(style: .continuous).fill(ghostEnabled ? theme.primary : theme.innerCellFill))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(ghostEnabled ? Color.clear : theme.cardBorderStroke, lineWidth: 0.5)
                    )
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiChrome)
                .accessibilityIdentifier("chart_ghost_toggle_button")
            }

            Button(action: onOpenSelector) {
                HStack(spacing: 4) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .semibold))
                    Text(strings.format("chart_series_count_dynamic", fraction.visible, fraction.total))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .monospacedDigit()
                }
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 10)
                .frame(height: 32)
                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                .overlay(Capsule(style: .continuous).strokeBorder(theme.cardBorderStroke, lineWidth: 0.5))
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityIdentifier("chart_series_selector_button")
        }
    }

    private var dualFlowLegendButton: some View {
        let waterColor = ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: theme.appearance).color
        let cupColor = ChartThemeTokens.liveMetricColor(for: .flow, appearance: theme.appearance).color
        let focusActive = focusedFlowMetric == .waterFlow || focusedFlowMetric == .flow

        return Button(action: onTapDualFlowFocus) {
            HStack(spacing: 5) {
                Circle()
                    .fill(waterColor)
                    .frame(width: 7, height: 7)
                    .opacity(focusedFlowMetric == .flow ? 0.45 : 1.0)
                Text(strings("task_chart_water_flow_short"))
                    .hoyiTypography(.caption, weightOverride: focusedFlowMetric == .waterFlow ? 700 : 550, singleLine: true)
                    .foregroundStyle(focusedFlowMetric == .flow ? theme.muted : theme.ink)
                Text("·")
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.muted)
                Circle()
                    .fill(cupColor)
                    .frame(width: 7, height: 7)
                    .opacity(focusedFlowMetric == .waterFlow ? 0.45 : 1.0)
                Text(strings("task_chart_cup_flow_short"))
                    .hoyiTypography(.caption, weightOverride: focusedFlowMetric == .flow ? 700 : 550, singleLine: true)
                    .foregroundStyle(focusedFlowMetric == .waterFlow ? theme.muted : theme.ink)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(
                Capsule(style: .continuous)
                    .fill(focusActive ? theme.selected : theme.innerCellFill)
            )
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiChrome)
        .accessibilityIdentifier("chart_dual_flow_focus_button")
    }

    private func legendDotItem(metric: LiveChartMetric) -> some View {
        let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: theme.appearance).color
        return HStack(spacing: 5) {
            if metric == .leverOpening {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color.opacity(ChartThemeTokens.leverOpeningStrokeOpacity))
                    .frame(width: 11, height: 2.5)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(Self.metricShortLabel(metric, strings: strings))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.ink)
        }
    }

    static func metricShortLabel(_ metric: LiveChartMetric, strings: HoyiStrings) -> String {
        switch metric {
        case .pressure: return strings("task_chart_pressure")
        case .water: return strings("task_chart_water")
        case .waterFlow: return strings("task_chart_water_flow")
        case .flow: return strings("task_chart_flow")
        case .temperature: return strings("task_chart_temperature")
        case .yield, .weight: return strings("chart_series_yield")
        case .leverOpening: return strings("chart_series_lever_short")
        }
    }
}

/// Compact display-only status bar for the active live Ghost reference track (1 MB stack-safe).
private struct GhostTrackStatusStrip: View {
    let ghostTrack: GhostShotTrack?
    let onOpenPicker: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Button(action: onOpenPicker) {
            HStack(spacing: 6) {
                Image(systemName: ghostTrack?.isPinned == true ? "pin.fill" : "sparkles")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.primary)

                if let track = ghostTrack, !track.isEmpty {
                    let durationStr = String(format: "%.1fs", track.durationSeconds)
                    let suffix = track.subtitle.map { " · \($0)" } ?? ""
                    Text(verbatim: "\(strings.bi("参考", "Ghost")) · \(track.title) (\(durationStr))\(suffix)")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                } else {
                    Text(strings.bi(
                        "参考轨已开启 · 暂无匹配的 5★ 记录，点此手动选择",
                        "Ghost on · No matching 5★ shot yet; tap to pick one"
                    ))
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(theme.muted)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(theme.innerCellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("chart_ghost_status_strip_button")
    }
}

// MARK: - 60fps Canvas Plot Renderer

private struct LiveMultiCurveCanvasPlot: View {
    let model: LiveExtractionCanvasChart.RenderModel
    let axisMode: TaskChartAxisMode
    let focusedScaleMetric: LiveChartMetric
    let focusedFlowMetric: LiveChartMetric?
    let flowMode: SharedFlowAxis.Mode
    let axisColumns: SharedFlowAxis.AxisColumns
    let suppressDualFlowFill: Bool
    let targetWaterFlowMlPerSecond: Double?
    let targetLiquidWeightGrams: Double?
    let stageMarkers: [ShotStageMarker]
    let ghostTrack: GhostShotTrack?
    let physicsOverlay: ShotPhysicsOverlayProjection?
    let chartTokens: ChartThemeTokens
    let appearance: AppAppearance
    let mutedColor: Color

    var body: some View {
        Canvas(rendersAsynchronously: true) { context, size in
            let insets = LiveExtractionCanvasChart.plotInsets(
                axisMode: axisMode,
                axisColumns: axisColumns
            )
            let plot = CGRect(
                x: insets.left,
                y: insets.top,
                width: max(size.width - insets.left - insets.right, 1),
                height: max(size.height - insets.top - insets.bottom, 1)
            )

            // Horizontal dashed gridlines (5 divisions matching 0..15 / 0..5 / 80..100 / 0..100)
            let gridMajor = chartTokens.liveGridMajor.color
            let axisStroke = chartTokens.liveAxisStroke.color
            for step in 0...5 {
                let y = plot.minY + plot.height * CGFloat(step) / 5.0
                var grid = Path()
                grid.move(to: CGPoint(x: plot.minX, y: y))
                grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                let style = step == 5
                    ? StrokeStyle(lineWidth: 0.8)
                    : StrokeStyle(lineWidth: 0.65, dash: [3, 4])
                context.stroke(grid, with: .color(step == 5 ? axisStroke : gridMajor), style: style)
            }

            // Draw Y-axes
            if axisMode == .focusedScale {
                let axis = FixedChartAxes.axis(for: focusedScaleMetric)
                let color = ChartThemeTokens.liveMetricColor(for: focusedScaleMetric, appearance: appearance).color
                Self.drawSingleYAxis(
                    context: &context,
                    plot: plot,
                    x: plot.minX - 5,
                    anchor: .trailing,
                    range: axis.range,
                    unit: focusedScaleMetric.unit,
                    color: color
                )
            } else {
                // Left columns: inner (`pressure`) closest to plot, outer (`temperature`) to its left.
                let leftMetrics = Array(axisColumns.left.reversed()) // [.pressure, .temperature]
                for (colIdx, metric) in leftMetrics.enumerated() {
                    let axis = FixedChartAxes.axis(for: metric)
                    let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: appearance).color
                    let x = plot.minX - 5 - CGFloat(colIdx) * 30
                    let alpha = colIdx == 0 ? chartTokens.primaryTickAlpha : chartTokens.secondaryTickAlpha
                    Self.drawSingleYAxis(
                        context: &context,
                        plot: plot,
                        x: x,
                        anchor: .trailing,
                        range: axis.range,
                        unit: metric.unit,
                        color: color.opacity(alpha)
                    )
                }

                // Right columns: inner shared flow axis (0–5, step 1) first, then yield / water.
                for (colIdx, metric) in axisColumns.right.enumerated() {
                    let x = plot.maxX + 5 + CGFloat(colIdx) * 30
                    let isSharedDualFlowCol = (colIdx == 0 && flowMode == .dual && metric.isFlowMetric)
                    if isSharedDualFlowCol {
                        let waterColor = ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: appearance).color
                        let cupColor = ChartThemeTokens.liveMetricColor(for: .flow, appearance: appearance).color
                        Self.drawSharedDualFlowAxis(
                            context: &context,
                            plot: plot,
                            x: x,
                            range: SharedFlowAxis.fixedAxis.range,
                            waterColor: waterColor,
                            cupColor: cupColor,
                            tickColor: mutedColor.opacity(chartTokens.primaryTickAlpha)
                        )
                    } else {
                        let axis = metric.isFlowMetric ? SharedFlowAxis.fixedAxis : FixedChartAxes.axis(for: metric)
                        let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: appearance).color
                        let alpha = colIdx == 0 ? chartTokens.primaryTickAlpha : chartTokens.secondaryTickAlpha
                        Self.drawSingleYAxis(
                            context: &context,
                            plot: plot,
                            x: x,
                            anchor: .leading,
                            range: axis.range,
                            unit: metric.unit,
                            color: color.opacity(alpha)
                        )
                    }
                }
            }

            // X-axis time ticks
            let totalSec = Int(max(model.timeEndMs, 1_000) / 1_000)
            Self.drawLabel(context: &context, text: "0s", color: mutedColor, at: CGPoint(x: plot.minX, y: plot.maxY + 11), anchor: .leading)
            Self.drawLabel(context: &context, text: "\(totalSec / 2)s", color: mutedColor, at: CGPoint(x: plot.midX, y: plot.maxY + 11), anchor: .center)
            Self.drawLabel(context: &context, text: "\(totalSec)s", color: mutedColor, at: CGPoint(x: plot.maxX, y: plot.maxY + 11), anchor: .trailing)

            // Target dashed water flow guideline bound strictly to WATER_FLOW (mL/s)
            if let targetFlow = targetWaterFlowMlPerSecond,
               targetFlow > 0,
               model.renderedSeries.contains(where: { $0.metric == .waterFlow })
            {
                let range = SharedFlowAxis.fixedAxis.range
                let clamped = min(max(targetFlow, range.low), range.high)
                let y = CGFloat(ChartScrubMath.yForValue(clamped, range: range, plotTop: Double(plot.minY), plotBottom: Double(plot.maxY)))
                let waterColor = ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: appearance).color
                var targetLine = Path()
                targetLine.move(to: CGPoint(x: plot.minX, y: y))
                targetLine.addLine(to: CGPoint(x: plot.maxX, y: y))
                context.stroke(
                    targetLine,
                    with: .color(waterColor.opacity(0.45)),
                    style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                )
            }

            // Target dashed next-stage liquid weight guideline bound to YIELD/WEIGHT (g)
            Self.drawTargetLiquidWeightGuideline(
                context: &context,
                plot: plot,
                targetWeightGrams: targetLiquidWeightGrams,
                renderedSeries: model.renderedSeries,
                axisMode: axisMode,
                focusedScaleMetric: focusedScaleMetric,
                appearance: appearance
            )

            // Cross-stage hot-switch vertical transition lines + non-overlapping `#1` / `#2` pills
            Self.drawStageMarkersOverlay(
                context: &context,
                plot: plot,
                stageMarkers: stageMarkers,
                timeStartMs: model.timeStartMs,
                timeEndMs: model.timeEndMs,
                mutedColor: mutedColor,
                isDark: appearance.dark
            )

            let metricsToDraw: [LiveExtractionCanvasChart.RenderSeries] = {
                if axisMode == .focusedScale {
                    return model.renderedSeries.filter { $0.metric == focusedScaleMetric || $0.metric == .leverOpening }
                }
                return model.renderedSeries
            }()

            // Pass 0: Semi-transparent dashed Ghost reference tracks (elapsedSeconds-aligned, zero BLE interaction)
            if let ghostTrack, !ghostTrack.isEmpty {
                let visibleMetricSet = Set(metricsToDraw.map(\.metric))
                let ghostMetrics: [LiveChartMetric] = GhostShotTrack.supportedMetrics.filter { metric in
                    if axisMode == .focusedScale {
                        return metric == focusedScaleMetric
                    }
                    return visibleMetricSet.contains(metric)
                }
                for metric in ghostMetrics {
                    let segments = ghostTrack.segments(for: metric)
                    guard !segments.isEmpty else { continue }
                    let range = metric.isFlowMetric
                        ? SharedFlowAxis.fixedAxis.range
                        : FixedChartAxes.axis(for: metric).range
                    let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: appearance).color
                        .opacity(GhostShotProjection.ghostStrokeOpacity)
                    Self.drawDashedGhostSegments(
                        segments: segments,
                        range: range,
                        color: color,
                        lineWidth: CGFloat(GhostShotProjection.ghostLineWidth),
                        dash: GhostShotProjection.ghostDashPattern.map { CGFloat($0) },
                        in: &context,
                        plot: plot,
                        timeStartMs: model.timeStartMs,
                        timeEndMs: model.timeEndMs
                    )
                }
            }

            // Pass 1: Area fills (pressure always gets soft area fill; flow gets fill only when not suppressed)
            for item in metricsToDraw where !item.segments.isEmpty {
                let shouldFill: Bool
                switch item.metric {
                case .pressure:
                    shouldFill = true
                case .waterFlow, .flow:
                    if flowMode == .dual {
                        shouldFill = !suppressDualFlowFill && focusedFlowMetric == item.metric
                    } else {
                        shouldFill = false
                    }
                default:
                    shouldFill = false
                }
                if shouldFill {
                    let color = ChartThemeTokens.liveMetricColor(for: item.metric, appearance: appearance).color
                    Self.drawAreaFill(
                        segments: item.segments,
                        range: item.range,
                        color: color,
                        isDark: appearance.dark,
                        in: &context,
                        plot: plot,
                        timeStartMs: model.timeStartMs,
                        timeEndMs: model.timeEndMs
                    )
                }
            }

            // Pass 2: Standard physical curves
            for item in metricsToDraw where item.metric != .leverOpening && !item.segments.isEmpty {
                let baseColor = ChartThemeTokens.liveMetricColor(for: item.metric, appearance: appearance).color
                var strokeWidth: CGFloat = item.metric == .pressure ? 2.4 : (item.metric.isFlowMetric ? 2.2 : 2.0)
                var opacity: Double = 1.0
                if flowMode == .dual, item.metric.isFlowMetric, let focusedFlowMetric {
                    if focusedFlowMetric == item.metric {
                        strokeWidth = 2.6
                    } else {
                        strokeWidth = 1.75
                        opacity = 0.55
                    }
                }
                if axisMode == .focusedScale {
                    strokeWidth = 2.6
                }

                Self.drawSplineSegments(
                    segments: item.segments,
                    range: item.range,
                    color: baseColor.opacity(opacity),
                    lineWidth: strokeWidth,
                    in: &context,
                    plot: plot,
                    timeStartMs: model.timeStartMs,
                    timeEndMs: model.timeEndMs,
                    drawTerminalHalo: false
                )
            }

            // Pass 3: Dynamic 7th monochrome left-lever opening curve (0..100% full plot height, no Y axis, no area fill)
            if let leverSeries = metricsToDraw.first(where: { $0.metric == .leverOpening }),
               !leverSeries.segments.isEmpty
            {
                let leverColor = ChartThemeTokens.liveMetricColor(for: .leverOpening, appearance: appearance).color
                    .opacity(ChartThemeTokens.leverOpeningStrokeOpacity)
                Self.drawSplineSegments(
                    segments: leverSeries.segments,
                    range: ChartRange(low: 0, high: 100),
                    color: leverColor,
                    lineWidth: 2.0,
                    in: &context,
                    plot: plot,
                    timeStartMs: model.timeStartMs,
                    timeEndMs: model.timeEndMs,
                    drawTerminalHalo: true
                )
            }

            // Pass 4: Optional historical physics overlay (puck resistance R + transient channeling spike markers)
            if let physicsOverlay, physicsOverlay.hasDiagnosticCurves {
                let resistanceColor: Color = appearance.dark
                    ? Color(red: 0.69, green: 0.56, blue: 0.98).opacity(0.85)
                    : Color(red: 0.44, green: 0.27, blue: 0.80).opacity(0.82)
                Self.drawDashedGhostSegments(
                    segments: physicsOverlay.resistanceSegments,
                    range: physicsOverlay.resistanceRange,
                    color: resistanceColor,
                    lineWidth: 1.8,
                    dash: [5, 3],
                    in: &context,
                    plot: plot,
                    timeStartMs: model.timeStartMs,
                    timeEndMs: model.timeEndMs
                )
                let spikeColor = Color(red: 0.85, green: 0.25, blue: 0.24)
                for spike in physicsOverlay.spikeMarkers {
                    guard spike.elapsedMs >= model.timeStartMs && spike.elapsedMs <= model.timeEndMs else { continue }
                    let x = CGFloat(ChartScrubMath.xForTime(
                        spike.elapsedMs,
                        plotLeft: Double(plot.minX),
                        plotRight: Double(plot.maxX),
                        timeStartMs: model.timeStartMs,
                        timeEndMs: model.timeEndMs
                    ))
                    var markerLine = Path()
                    markerLine.move(to: CGPoint(x: x, y: plot.minY))
                    markerLine.addLine(to: CGPoint(x: x, y: plot.maxY))
                    context.stroke(
                        markerLine,
                        with: .color(spikeColor.opacity(0.35)),
                        style: StrokeStyle(lineWidth: 1.0, dash: [3, 3])
                    )
                    if let r = spike.resistanceBarPerMlS {
                        let clampedR = min(max(r, physicsOverlay.resistanceRange.low), physicsOverlay.resistanceRange.high)
                        let y = CGFloat(ChartScrubMath.yForValue(
                            clampedR,
                            range: physicsOverlay.resistanceRange,
                            plotTop: Double(plot.minY),
                            plotBottom: Double(plot.maxY)
                        ))
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)),
                            with: .color(spikeColor)
                        )
                    }
                }
            }
        }
    }

    private nonisolated static func drawTargetLiquidWeightGuideline(
        context: inout GraphicsContext,
        plot: CGRect,
        targetWeightGrams: Double?,
        renderedSeries: [LiveExtractionCanvasChart.RenderSeries],
        axisMode: TaskChartAxisMode,
        focusedScaleMetric: LiveChartMetric,
        appearance: AppAppearance
    ) {
        guard let targetWeightG = targetWeightGrams,
              targetWeightG > 0,
              let weightSeries = renderedSeries.first(where: { $0.metric == .yield || $0.metric == .weight }),
              (axisMode != .focusedScale || focusedScaleMetric == .yield || focusedScaleMetric == .weight) else {
            return
        }
        let range = weightSeries.range
        guard targetWeightG >= range.low && targetWeightG <= range.high else { return }
        let y = CGFloat(ChartScrubMath.yForValue(
            targetWeightG,
            range: range,
            plotTop: Double(plot.minY),
            plotBottom: Double(plot.maxY)
        ))
        let weightColor = ChartThemeTokens.liveMetricColor(for: weightSeries.metric, appearance: appearance).color
        var weightLine = Path()
        weightLine.move(to: CGPoint(x: plot.minX, y: y))
        weightLine.addLine(to: CGPoint(x: plot.maxX, y: y))
        context.stroke(
            weightLine,
            with: .color(weightColor.opacity(0.62)),
            style: StrokeStyle(lineWidth: 1.25, dash: [5, 4])
        )
        let label = String(format: "%.1f g", locale: Locale(identifier: "en_US_POSIX"), targetWeightG)
        drawLabel(
            context: &context,
            text: label,
            color: weightColor.opacity(0.9),
            at: CGPoint(x: plot.maxX - 4, y: max(plot.minY + 9, y - 8)),
            anchor: .trailing
        )
    }

    private nonisolated static func drawStageMarkersOverlay(
        context: inout GraphicsContext,
        plot: CGRect,
        stageMarkers: [ShotStageMarker],
        timeStartMs: Int64,
        timeEndMs: Int64,
        mutedColor: Color,
        isDark: Bool
    ) {
        guard !stageMarkers.isEmpty else { return }
        let placements = ShotStagePillLayout.place(
            markers: stageMarkers,
            plotLeft: Double(plot.minX),
            plotRight: Double(plot.maxX),
            timeStartMs: timeStartMs,
            timeEndMs: timeEndMs,
            pillWidthPt: 24,
            minGapPt: 6
        )
        for marker in stageMarkers where marker.elapsedMs > timeStartMs && marker.elapsedMs <= timeEndMs {
            let x = CGFloat(ChartScrubMath.xForTime(
                marker.elapsedMs,
                plotLeft: Double(plot.minX),
                plotRight: Double(plot.maxX),
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            ))
            var cutLine = Path()
            cutLine.move(to: CGPoint(x: x, y: plot.minY))
            cutLine.addLine(to: CGPoint(x: x, y: plot.maxY))
            context.stroke(
                cutLine,
                with: .color(mutedColor.opacity(0.42)),
                style: StrokeStyle(lineWidth: 1.0, dash: [3, 3])
            )
        }
        let pillFill = isDark ? Color.white.opacity(0.14) : Color.black.opacity(0.08)
        let pillTextColor = isDark ? Color.white.opacity(0.88) : Color.black.opacity(0.75)
        for pill in placements {
            let rect = CGRect(
                x: CGFloat(pill.pillLeft),
                y: plot.minY + 3,
                width: CGFloat(pill.pillRight - pill.pillLeft),
                height: 15
            )
            context.fill(
                Path(roundedRect: rect, cornerRadius: 7.5),
                with: .color(pillFill)
            )
            context.draw(
                Text(verbatim: pill.label)
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .foregroundStyle(pillTextColor),
                at: CGPoint(x: rect.midX, y: rect.midY),
                anchor: .center
            )
        }
    }

    private nonisolated static func drawDashedGhostSegments(
        segments: [[ChartValue]],
        range: ChartRange,
        color: Color,
        lineWidth: CGFloat,
        dash: [CGFloat],
        in context: inout GraphicsContext,
        plot: CGRect,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) {
        let clipRect = plot
        context.drawLayer { layer in
            layer.clip(to: Path(clipRect))
            for segment in segments where segment.count >= 2 {
                let pts = mappedPoints(
                    segment: segment,
                    range: range,
                    plot: plot,
                    timeStartMs: timeStartMs,
                    timeEndMs: timeEndMs
                )
                let cubics = MonotoneCubicSpline.cubics(points: pts)
                guard let first = cubics.first else { continue }
                var path = Path()
                path.move(to: CGPoint(x: first.start.x, y: first.start.y))
                for cubic in cubics {
                    path.addCurve(
                        to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                        control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                        control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                    )
                }
                layer.stroke(
                    path,
                    with: .color(color),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash)
                )
            }
        }
    }

    private nonisolated static func drawSingleYAxis(
        context: inout GraphicsContext,
        plot: CGRect,
        x: CGFloat,
        anchor: UnitPoint,
        range: ChartRange,
        unit: String,
        color: Color
    ) {
        drawLabel(context: &context, text: unit, color: color, at: CGPoint(x: x, y: plot.minY - 10), anchor: anchor)
        let topText = formatTick(range.high)
        let midText = formatTick((range.low + range.high) * 0.5)
        let lowText = formatTick(range.low)
        drawLabel(context: &context, text: topText, color: color, at: CGPoint(x: x, y: plot.minY + 3), anchor: anchor)
        drawLabel(context: &context, text: midText, color: color.opacity(0.72), at: CGPoint(x: x, y: plot.midY), anchor: anchor)
        drawLabel(context: &context, text: lowText, color: color, at: CGPoint(x: x, y: plot.maxY - 2), anchor: anchor)
    }

    private nonisolated static func drawSharedDualFlowAxis(
        context: inout GraphicsContext,
        plot: CGRect,
        x: CGFloat,
        range: ChartRange,
        waterColor: Color,
        cupColor: Color,
        tickColor: Color
    ) {
        // Dual-color header dots (`● ●`) sharing 1 axis column (zero extra column width, zero overlap).
        let headerY = plot.minY - 10
        let dotR: CGFloat = 2.8
        context.fill(
            Path(ellipseIn: CGRect(x: x, y: headerY - dotR, width: dotR * 2, height: dotR * 2)),
            with: .color(waterColor)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: x + dotR * 2 + 3.5, y: headerY - dotR, width: dotR * 2, height: dotR * 2)),
            with: .color(cupColor)
        )

        // Fixed 0–5 ticks with step 1 (all 6 ticks when plot height allows; condensed on tiny plots).
        let drawEveryStep = plot.height >= 120
        for step in 0...5 {
            let show = drawEveryStep || step == 0 || step == 2 || step == 5
            guard show else { continue }
            let val = range.high - (range.high - range.low) * Double(step) / 5.0
            let y = plot.minY + plot.height * CGFloat(step) / 5.0
            drawLabel(
                context: &context,
                text: formatTick(val),
                color: tickColor,
                at: CGPoint(x: x, y: y),
                anchor: .leading
            )
        }
    }

    private nonisolated static func drawAreaFill(
        segments: [[ChartValue]],
        range: ChartRange,
        color: Color,
        isDark: Bool,
        in context: inout GraphicsContext,
        plot: CGRect,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) {
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [
                color.opacity(isDark ? 0.22 : 0.13),
                color.opacity(0.01),
            ]),
            startPoint: CGPoint(x: plot.midX, y: plot.minY),
            endPoint: CGPoint(x: plot.midX, y: plot.maxY)
        )
        for segment in segments where segment.count >= 2 {
            let pts = mappedPoints(
                segment: segment,
                range: range,
                plot: plot,
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            )
            let cubics = MonotoneCubicSpline.cubics(points: pts)
            guard let first = cubics.first, let last = cubics.last else { continue }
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
    }

    private nonisolated static func drawSplineSegments(
        segments: [[ChartValue]],
        range: ChartRange,
        color: Color,
        lineWidth: CGFloat,
        in context: inout GraphicsContext,
        plot: CGRect,
        timeStartMs: Int64,
        timeEndMs: Int64,
        drawTerminalHalo: Bool
    ) {
        var lastEndpoint: CGPoint?
        for segment in segments where !segment.isEmpty {
            let pts = mappedPoints(
                segment: segment,
                range: range,
                plot: plot,
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            )
            if let last = pts.last {
                lastEndpoint = CGPoint(x: last.x, y: last.y)
            }
            let cubics = MonotoneCubicSpline.cubics(points: pts)
            guard let first = cubics.first else {
                if let solo = pts.first {
                    let r = max(2.2, lineWidth)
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
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
            )
        }

        if let end = lastEndpoint {
            if drawTerminalHalo {
                let haloR: CGFloat = 6.5
                context.fill(
                    Path(ellipseIn: CGRect(x: end.x - haloR, y: end.y - haloR, width: haloR * 2, height: haloR * 2)),
                    with: .color(color.opacity(0.22))
                )
            }
            let dotR: CGFloat = drawTerminalHalo ? 3.2 : 2.6
            context.fill(
                Path(ellipseIn: CGRect(x: end.x - dotR, y: end.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(color)
            )
        }
    }

    private nonisolated static func mappedPoints(
        segment: [ChartValue],
        range: ChartRange,
        plot: CGRect,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) -> [MonotoneCubicPoint] {
        segment.map { item in
            let x = ChartScrubMath.xForTime(
                item.elapsedMs,
                plotLeft: Double(plot.minX),
                plotRight: Double(plot.maxX),
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs
            )
            let clampedVal = min(max(item.value, range.low), range.high)
            let y = ChartScrubMath.yForValue(
                clampedVal,
                range: range,
                plotTop: Double(plot.minY),
                plotBottom: Double(plot.maxY)
            )
            return MonotoneCubicPoint(x: x, y: y)
        }
    }

    private nonisolated static func drawLabel(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        at point: CGPoint,
        anchor: UnitPoint
    ) {
        context.draw(
            Text(text)
                .font(.system(size: 9.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(color),
            at: point,
            anchor: anchor
        )
    }

    private nonisolated static func formatTick(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.05 {
            return "\(Int(value.rounded()))"
        }
        return String(format: "%.1f", value)
    }
}

// MARK: - 180ms Eased Monochrome Lever Follow Pill (`拨杆 XX%`)

private struct LeverOpeningFollowPillOverlay: View {
    let percent: Int
    let plotInsets: LiveExtractionCanvasChart.PlotInsets
    let isDark: Bool

    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let clamped = min(max(percent, 0), 100)
        let fraction = CGFloat(clamped) / 100.0
        let fill = isDark
            ? Color(red: 0.933, green: 0.933, blue: 0.957) // #EEEEF4
            : Color(red: 0.110, green: 0.110, blue: 0.129) // #1C1C21
        let ink = isDark
            ? Color(red: 0.051, green: 0.051, blue: 0.059)
            : Color.white

        GeometryReader { geo in
            let plotHeight = max(geo.size.height - plotInsets.top - plotInsets.bottom, 1)
            let pillHeight: CGFloat = 22
            let rawY = plotInsets.top + plotHeight * (1.0 - fraction)
            let clampedY = min(
                max(rawY, plotInsets.top + pillHeight / 2),
                geo.size.height - plotInsets.bottom - pillHeight / 2
            )
            let trailingX = max(plotInsets.left + 44, geo.size.width - plotInsets.right - 8)

            HStack(spacing: 4) {
                Circle()
                    .fill(ink)
                    .frame(width: 5, height: 5)
                Text("\(strings("chart_series_lever_short")) \(clamped)%")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(height: pillHeight)
            .background(Capsule(style: .continuous).fill(fill))
            .shadow(color: Color.black.opacity(isDark ? 0.35 : 0.14), radius: 4, x: 0, y: 1)
            .position(x: trailingX - 38, y: clampedY)
            .animation(
                HoyiMotion.isDisabledForUITests
                    ? nil
                    : .easeOut(duration: Double(ChartThemeTokens.leverOpeningPillInterpolationMs) / 1_000.0),
                value: clamped
            )
            .accessibilityIdentifier("chart_lever_opening_pill")
        }
    }
}

// MARK: - Curve Selector Sheet (`曲线 N/6` / `N/7`)

struct ChartSeriesSelectorSheet: View {
    let selection: ChartSeriesSelection.State
    let leverAvailable: Bool
    let onToggle: (LiveChartMetric) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let canUncheckStandard = selection.visible.count > 1

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HoyiGroupedSection(
                        title: strings("chart_series_title"),
                        footer: canUncheckStandard ? strings("chart_series_hint_compact") : strings("chart_series_keep_one"),
                        photoWallpaper: false,
                        contentPadding: 12,
                        spacing: 8
                    ) {
                        VStack(spacing: 6) {
                            ForEach(LiveChartMetric.selectableLiveMetrics) { metric in
                                let isOn = selection.visible.contains(metric)
                                let lockedLast = isOn && !canUncheckStandard
                                seriesRow(
                                    metric: metric,
                                    isOn: isOn,
                                    disabled: lockedLast
                                )
                            }

                            if leverAvailable {
                                HoyiHairlineDivider()
                                    .padding(.vertical, 4)
                                seriesRow(
                                    metric: .leverOpening,
                                    isOn: selection.leverOpeningVisible,
                                    disabled: false
                                )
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

    private func seriesRow(
        metric: LiveChartMetric,
        isOn: Bool,
        disabled: Bool
    ) -> some View {
        let color = ChartThemeTokens.liveMetricColor(for: metric, appearance: theme.appearance).color
        return Button {
            onToggle(metric)
        } label: {
            HStack(spacing: 10) {
                if metric == .leverOpening {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color.opacity(ChartThemeTokens.leverOpeningStrokeOpacity))
                        .frame(width: 14, height: 3.5)
                } else {
                    Circle()
                        .fill(color)
                        .frame(width: 10, height: 10)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(metricTitle(metric))
                        .hoyiTypography(.action, weightOverride: isOn ? 700 : 500)
                        .foregroundStyle(theme.ink)
                    Text(metric.unit)
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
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
        .accessibilityIdentifier("chart_series_option_\(metric.rawValue.lowercased())")
    }

    private func metricTitle(_ metric: LiveChartMetric) -> String {
        switch metric {
        case .pressure: return strings("task_chart_pressure")
        case .water: return strings("task_chart_water")
        case .waterFlow: return strings("task_chart_water_flow")
        case .flow: return strings("task_chart_flow")
        case .temperature: return strings("task_chart_temperature")
        case .yield, .weight: return strings("chart_series_yield")
        case .leverOpening: return strings("chart_series_lever_opening")
        }
    }
}

// MARK: - Single-Shot Historical Scrub Overlay, Floating Raw Readout & Control Bar

private struct SingleShotScrubPlotOverlay: View {
    let rawPoints: [ShotPoint]
    let timeStartMs: Int64
    let timeEndMs: Int64
    let plotInsets: LiveExtractionCanvasChart.PlotInsets
    let axisMode: TaskChartAxisMode
    let focusedScaleMetric: LiveChartMetric
    let effectiveVisible: Set<LiveChartMetric>
    let leverAvailable: Bool
    let activeSnapshot: SingleShotScrubSnapshot?
    let chartTokens: ChartThemeTokens
    let onSelectPointIndex: (Int) -> Void
    var onScrubEnd: () -> Void = {}

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        GeometryReader { geo in
            let plot = CGRect(
                x: plotInsets.left,
                y: plotInsets.top,
                width: max(geo.size.width - plotInsets.left - plotInsets.right, 1),
                height: max(geo.size.height - plotInsets.top - plotInsets.bottom, 1)
            )

            ZStack(alignment: .topLeading) {
                HorizontalChartScrubOverlay(
                    onDragX: { locationX in
                        let rawMs = ChartScrubMath.timeForX(
                            Double(locationX),
                            plotLeft: Double(plot.minX),
                            plotRight: Double(plot.maxX),
                            timeStartMs: timeStartMs,
                            timeEndMs: timeEndMs
                        )
                        if let snapped = SingleShotScrubProjection.snap(
                            rawTimeMs: rawMs,
                            in: rawPoints,
                            visibleMetrics: effectiveVisible,
                            leverAvailable: leverAvailable,
                            timeStartMs: timeStartMs,
                            timeEndMs: timeEndMs
                        ) {
                            onSelectPointIndex(snapped.pointIndex)
                        }
                    },
                    onEnd: onScrubEnd
                )

                if let snapshot = activeSnapshot {
                    let rawX = ChartScrubMath.xForTime(
                        snapshot.timeMs,
                        plotLeft: Double(plot.minX),
                        plotRight: Double(plot.maxX),
                        timeStartMs: timeStartMs,
                        timeEndMs: timeEndMs
                    )
                    let crosshairX = min(max(CGFloat(rawX), plot.minX), plot.maxX)
                    let crosshairColor = theme.ink.opacity(0.55)
                    let canvasBg = chartTokens.livePlotCanvas.color
                    let appearance = theme.appearance

                    Canvas { context, _ in
                        var line = Path()
                        line.move(to: CGPoint(x: crosshairX, y: plot.minY))
                        line.addLine(to: CGPoint(x: crosshairX, y: plot.maxY))
                        context.stroke(
                            line,
                            with: .color(crosshairColor),
                            style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
                        )

                        for marker in Self.markerEntries(
                            snapshot: snapshot,
                            axisMode: axisMode,
                            focusedScaleMetric: focusedScaleMetric,
                            effectiveVisible: effectiveVisible,
                            leverAvailable: leverAvailable
                        ) {
                            let clampedVal = min(max(marker.value, marker.range.low), marker.range.high)
                            let y = CGFloat(
                                ChartScrubMath.yForValue(
                                    clampedVal,
                                    range: marker.range,
                                    plotTop: Double(plot.minY),
                                    plotBottom: Double(plot.maxY)
                                )
                            )
                            let color = ChartThemeTokens.liveMetricColor(for: marker.metric, appearance: appearance).color
                            let outerR: CGFloat = 5.0
                            let innerR: CGFloat = 3.2
                            context.fill(
                                Path(ellipseIn: CGRect(x: crosshairX - outerR, y: y - outerR, width: outerR * 2, height: outerR * 2)),
                                with: .color(canvasBg)
                            )
                            context.fill(
                                Path(ellipseIn: CGRect(x: crosshairX - innerR, y: y - innerR, width: innerR * 2, height: innerR * 2)),
                                with: .color(color)
                            )
                        }
                    }
                    .allowsHitTesting(false)

                    let visibleCount = Self.visibleMetricCount(
                        effectiveVisible: effectiveVisible,
                        leverAvailable: leverAvailable
                    )
                    let preferredWidth: CGFloat = visibleCount > 3 ? 196 : 156
                    let cardWidth = min(preferredWidth, max(plot.width - 8, 124))
                    let originX = CGFloat(
                        SingleShotScrubProjection.tooltipFrameOriginX(
                            crosshairX: Double(crosshairX),
                            plotLeft: Double(plot.minX + 4),
                            plotRight: Double(plot.maxX - 4),
                            cardWidth: Double(cardWidth),
                            gap: 10.0
                        )
                    )

                    SingleShotScrubReadoutCard(
                        snapshot: snapshot,
                        effectiveVisible: effectiveVisible,
                        leverAvailable: leverAvailable
                    )
                    .frame(width: cardWidth, alignment: .leading)
                    .offset(x: originX, y: plot.minY + 4)
                    .allowsHitTesting(false)
                    .hoyiTypeBoundary()
                }
            }
        }
    }

    private struct MarkerEntry {
        let metric: LiveChartMetric
        let value: Double
        let range: ChartRange
    }

    private nonisolated static func visibleMetricCount(
        effectiveVisible: Set<LiveChartMetric>,
        leverAvailable: Bool
    ) -> Int {
        var count = LiveChartMetric.selectableLiveMetrics.filter { effectiveVisible.contains($0) }.count
        if leverAvailable && effectiveVisible.contains(.leverOpening) {
            count += 1
        }
        return count
    }

    private nonisolated static func markerEntries(
        snapshot: SingleShotScrubSnapshot,
        axisMode: TaskChartAxisMode,
        focusedScaleMetric: LiveChartMetric,
        effectiveVisible: Set<LiveChartMetric>,
        leverAvailable: Bool
    ) -> [MarkerEntry] {
        var metrics = LiveChartMetric.selectableLiveMetrics.filter { effectiveVisible.contains($0) }
        if leverAvailable && effectiveVisible.contains(.leverOpening) {
            metrics.append(.leverOpening)
        }
        if axisMode == .focusedScale {
            metrics = metrics.filter { $0 == focusedScaleMetric || $0 == .leverOpening }
        }
        var result: [MarkerEntry] = []
        result.reserveCapacity(metrics.count)
        for metric in metrics {
            switch metric {
            case .pressure:
                if let val = snapshot.pressureBar {
                    result.append(MarkerEntry(metric: .pressure, value: val, range: FixedChartAxes.axis(for: .pressure).range))
                }
            case .temperature:
                if let val = snapshot.temperatureC {
                    result.append(MarkerEntry(metric: .temperature, value: val, range: FixedChartAxes.axis(for: .temperature).range))
                }
            case .waterFlow:
                if let val = snapshot.waterFlowMlPerSec {
                    result.append(MarkerEntry(metric: .waterFlow, value: val, range: SharedFlowAxis.fixedAxis.range))
                }
            case .flow:
                if let val = snapshot.cupFlowGramsPerSec {
                    result.append(MarkerEntry(metric: .flow, value: val, range: SharedFlowAxis.fixedAxis.range))
                }
            case .water:
                if let val = snapshot.waterMl {
                    result.append(MarkerEntry(metric: .water, value: val, range: FixedChartAxes.axis(for: .water).range))
                }
            case .yield, .weight:
                if let val = snapshot.yieldGrams {
                    result.append(MarkerEntry(metric: .yield, value: val, range: FixedChartAxes.axis(for: .yield).range))
                }
            case .leverOpening:
                if let pct = snapshot.leverOpeningPercent {
                    result.append(MarkerEntry(metric: .leverOpening, value: Double(pct), range: ChartRange(low: 0, high: 100)))
                }
            }
        }
        return result
    }
}

private struct SingleShotScrubReadoutCard: View {
    private static let posix = Locale(identifier: "en_US_POSIX")

    let snapshot: SingleShotScrubSnapshot
    let effectiveVisible: Set<LiveChartMetric>
    let leverAvailable: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private struct MetricReadoutItem: Identifiable {
        let metric: LiveChartMetric
        let valueText: String

        var id: LiveChartMetric { metric }
    }

    private var items: [MetricReadoutItem] {
        var result: [MetricReadoutItem] = []
        let ordered = LiveChartMetric.selectableLiveMetrics.filter { effectiveVisible.contains($0) }
        for metric in ordered {
            result.append(MetricReadoutItem(metric: metric, valueText: formattedValue(for: metric)))
        }
        if leverAvailable && effectiveVisible.contains(.leverOpening) {
            result.append(MetricReadoutItem(metric: .leverOpening, valueText: formattedValue(for: .leverOpening)))
        }
        return result
    }

    var body: some View {
        let rows = items
        let useTwoColumns = rows.count > 3

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: ChartScrubMath.formatSeconds(snapshot.timeMs))
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 2)
                if let provenanceLabel = provenancePillText {
                    Text(provenanceLabel)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(provenanceForeground)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(provenanceBackground)
                        )
                }
            }

            if useTwoColumns {
                let rowCount = (rows.count + 1) / 2
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(0..<rowCount, id: \.self) { rowIdx in
                        let leftIdx = rowIdx * 2
                        let rightIdx = leftIdx + 1
                        HStack(spacing: 6) {
                            metricCell(rows[leftIdx])
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if rightIdx < rows.count {
                                metricCell(rows[rightIdx])
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Spacer(minLength: 0)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 2.5) {
                    ForEach(rows) { item in
                        metricCell(item)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(theme.surface.opacity(theme.isDark ? 0.94 : 0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(theme.isDark ? 0.35 : 0.12), radius: 6, x: 0, y: 2)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("history_chart_scrub_readout")
    }

    private func metricCell(_ item: MetricReadoutItem) -> some View {
        let color = ChartThemeTokens.liveMetricColor(for: item.metric, appearance: theme.appearance).color
        return HStack(spacing: 4) {
            if item.metric == .leverOpening {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color.opacity(ChartThemeTokens.leverOpeningStrokeOpacity))
                    .frame(width: 8, height: 2.5)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(verbatim: item.valueText)
                .font(.system(size: 10.5, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(theme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
    }

    private var provenancePillText: String? {
        switch snapshot.beverageProvenance {
        case .confirmed:
            return strings.bi("净液重(确认)", "Net (Confirmed)")
        case .estimated:
            return strings.bi("净液重(估算)", "Net (Estimated)")
        case .rawScaleFallback:
            return strings.bi("原始秤重", "Raw Scale")
        case .none:
            return nil
        }
    }

    private var provenanceForeground: Color {
        switch snapshot.beverageProvenance {
        case .confirmed:
            return theme.primary
        case .estimated:
            return theme.preheatAmber
        case .rawScaleFallback, .none:
            return theme.muted
        }
    }

    private var provenanceBackground: Color {
        switch snapshot.beverageProvenance {
        case .confirmed:
            return theme.primary.opacity(theme.isDark ? 0.22 : 0.12)
        case .estimated:
            return theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14)
        case .rawScaleFallback, .none:
            return theme.innerCellFill
        }
    }

    private func formattedValue(for metric: LiveChartMetric) -> String {
        switch metric {
        case .pressure:
            return snapshot.pressureBar.map { String(format: "%.1f bar", locale: Self.posix, $0) } ?? "—"
        case .temperature:
            return snapshot.temperatureC.map { String(format: "%.1f °C", locale: Self.posix, $0) } ?? "—"
        case .waterFlow:
            return snapshot.waterFlowMlPerSec.map { String(format: "%.1f mL/s", locale: Self.posix, $0) } ?? "—"
        case .flow:
            return snapshot.cupFlowGramsPerSec.map { String(format: "%.2f g/s", locale: Self.posix, $0) } ?? "—"
        case .water:
            return snapshot.waterMl.map { String(format: "%.1f ml", locale: Self.posix, $0) } ?? "—"
        case .yield, .weight:
            guard let yield = snapshot.yieldGrams else { return "—" }
            let prefix = snapshot.beverageProvenance == .estimated ? "≈ " : ""
            return "\(prefix)\(String(format: "%.1f g", locale: Self.posix, yield))"
        case .leverOpening:
            return snapshot.leverOpeningPercent.map { "\($0)%" } ?? "—"
        }
    }
}

private struct SingleShotScrubControlBar: View {
    let activeSnapshot: SingleShotScrubSnapshot?
    let photoWallpaper: Bool
    let onClear: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "scope")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(activeSnapshot != nil ? theme.primary : theme.muted)

            if let snapshot = activeSnapshot {
                Text(strings.bi(
                    "时刻：\(ChartScrubMath.formatSeconds(snapshot.timeMs))",
                    "Time: \(ChartScrubMath.formatSeconds(snapshot.timeMs))"
                ))
                .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                .foregroundStyle(theme.ink)
            } else {
                Text(strings.bi(
                    "左右拖动曲线查看实测数值",
                    "Drag horizontally to inspect measured values"
                ))
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .lineLimit(2)
            }

            Spacer(minLength: 4)

            if activeSnapshot != nil {
                Button(action: onClear) {
                    Text(strings.bi("清除", "Clear"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
                .accessibilityIdentifier("history_chart_scrub_clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .hoyiSurface(
            activeSnapshot != nil ? .selectedCard : .innerCell,
            cornerRadius: theme.innerCellRadius,
            photoWallpaper: photoWallpaper
        )
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_chart_scrub_bar")
    }
}

#if canImport(UIKit)
/// UIKit-backed horizontal-only pan overlay that yields vertical drags immediately to an
/// enclosing `ScrollView` via `gestureRecognizerShouldBegin`, preventing SwiftUI `DragGesture`
/// from stalling vertical scrolling when a touch starts over a chart on iOS 26.
struct HorizontalChartScrubOverlay: UIViewRepresentable {
    let onDragX: (CGFloat) -> Void
    var onEnd: () -> Void = {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onDragX: onDragX, onEnd: onEnd)
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        view.addGestureRecognizer(pan)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onDragX = onDragX
        context.coordinator.onEnd = onEnd
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onDragX: (CGFloat) -> Void
        var onEnd: () -> Void

        init(onDragX: @escaping (CGFloat) -> Void, onEnd: @escaping () -> Void) {
            self.onDragX = onDragX
            self.onEnd = onEnd
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else { return false }
            let v = pan.velocity(in: view)
            return abs(v.x) > abs(v.y) * 1.15 && abs(v.x) > 1
        }

        @objc func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            switch pan.state {
            case .began, .changed:
                onDragX(pan.location(in: view).x)
            case .ended, .cancelled, .failed:
                onEnd()
            default:
                break
            }
        }
    }
}
#else
struct HorizontalChartScrubOverlay: View {
    let onDragX: (CGFloat) -> Void
    var onEnd: () -> Void = {}

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard abs(value.translation.width) > abs(value.translation.height) * 1.15 else { return }
                        onDragX(value.location.x)
                    }
                    .onEnded { _ in onEnd() }
            )
    }
}
#endif
