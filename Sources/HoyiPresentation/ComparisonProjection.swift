import Foundation
import HoyiData
import HoyiSession

/// Saved dual-shot comparison metrics matching upstream `TwoCupComparisonData` (`#372` / `#379`).
/// `FLOW` (scale derivative) remains live-only; `WATER_FLOW` (machine flowmeter mL/s) is always shown;
/// `WEIGHT`, `YIELD`, and `LEVER_OPENING` appear on demand when at least one cup has valid samples.
public enum ComparisonMetric: String, CaseIterable, Equatable, Hashable, Sendable {
    case pressure
    case water
    case waterFlow
    case temperature
    case weight
    case yield
    case leverOpening

    public var unit: String {
        switch self {
        case .pressure: return "bar"
        case .water: return "ml"
        case .waterFlow: return "mL/s"
        case .temperature: return "°C"
        case .weight: return "g"
        case .yield: return "g"
        case .leverOpening: return "%"
        }
    }

    public var minSpan: Double {
        switch self {
        case .pressure: return 4
        case .water, .weight, .yield: return 10
        case .waterFlow: return 2
        case .temperature: return 5
        case .leverOpening: return 100
        }
    }

    public var emptyLow: Double {
        self == .temperature ? 88 : 0
    }

    public var emptyHigh: Double {
        switch self {
        case .pressure: return 10
        case .water, .weight, .yield: return 40
        case .waterFlow: return 4
        case .temperature: return 98
        case .leverOpening: return 100
        }
    }

    public var anchorZero: Bool {
        self != .temperature
    }

    public var scrubDecimals: Int {
        switch self {
        case .weight, .temperature: return 2
        case .pressure, .water, .waterFlow, .yield: return 1
        case .leverOpening: return 0
        }
    }

    /// True for metrics omitted when neither compared cup contains valid samples.
    public var isOnDemand: Bool {
        self == .weight || self == .yield || self == .leverOpening
    }

    /// Corresponding unified `LiveChartMetric` (used for Layer-2 colors and static smoothing).
    public var liveMetric: LiveChartMetric {
        switch self {
        case .pressure: return .pressure
        case .water: return .water
        case .waterFlow: return .waterFlow
        case .temperature: return .temperature
        case .weight: return .weight
        case .yield: return .yield
        case .leverOpening: return .leverOpening
        }
    }
}

public extension ChartSeriesSelection {
    /// Persisted value-type selection state for `PreferenceGroup.chartSeries`
    /// (`visible` 6-curve set + independent `lever_opening_visible` toggle).
    struct State: Equatable, Sendable {
        public var visible: Set<LiveChartMetric>
        public var leverOpeningVisible: Bool

        public static let `default` = State(
            visible: ChartSeriesSelection.defaults,
            leverOpeningVisible: ChartSeriesSelection.leverDefaultVisible
        )

        public init(
            visible: Set<LiveChartMetric> = ChartSeriesSelection.defaults,
            leverOpeningVisible: Bool = ChartSeriesSelection.leverDefaultVisible
        ) {
            let filtered = visible.intersection(ChartSeriesSelection.selectableMetrics)
            self.visible = filtered.isEmpty ? ChartSeriesSelection.defaults : filtered
            self.leverOpeningVisible = leverOpeningVisible
        }

        public func effectiveVisible(leverAvailable: Bool) -> Set<LiveChartMetric> {
            ChartSeriesSelection.effectiveVisible(
                selected: visible,
                leverAvailable: leverAvailable,
                leverVisible: leverOpeningVisible
            )
        }

        public func selectorFraction(leverAvailable: Bool) -> (visible: Int, total: Int) {
            ChartSeriesSelection.selectorFraction(
                selected: visible,
                leverAvailable: leverAvailable,
                leverVisible: leverOpeningVisible
            )
        }

        public func toggling(_ metric: LiveChartMetric) -> State {
            if metric == .leverOpening {
                return State(visible: visible, leverOpeningVisible: !leverOpeningVisible)
            }
            return State(
                visible: ChartSeriesSelection.toggle(visible, metric: metric),
                leverOpeningVisible: leverOpeningVisible
            )
        }
    }
}

public extension ShotPoint {
    /// Non-brewing packets without the `0x20` brew-wait bit hide pressure rather than faking zero.
    var chartPressureBar: Double? {
        if brewing == false && ((statusBits ?? 0) & 0x20) != 0x20 {
            return nil
        }
        return Double(pressureTenthsBar) / 10.0
    }

    /// Machine physical water flow (`mL/s`); blank during explicit `brewing == false` pauses
    /// and clamped non-negative otherwise.
    var chartWaterFlowMlPerSecond: Double? {
        guard brewing != false else { return nil }
        return max(0.0, Double(machineFlowTenthsMlPerSecond) / 10.0)
    }

    /// Left-lever manual opening (`0...100%`); blank during explicit `brewing == false`
    /// or when absent / out of range.
    var chartLeverOpeningPercent: Double? {
        guard brewing != false,
              let percent = leverOpeningPercent,
              (0...100).contains(percent) else {
            return nil
        }
        return Double(percent)
    }

    /// Measured brew temperature adjusted by recorded `0x83` compensation; legacy/unknown keeps raw.
    var displayTemperatureHundredthsC: Int {
        BrewTemperaturePolicy.correctedTemperatureOrRaw(
            rawHundredthsC: temperatureHundredthsC,
            compensationTenthsC: brewCompensationTenthsC
        )
    }

    var displayTemperatureC: Double {
        Double(displayTemperatureHundredthsC) / 100.0
    }
}

public struct ChartValue: Equatable, Sendable {
    public let elapsedMs: Int64
    public let value: Double
    public let estimated: Bool

    public init(elapsedMs: Int64, value: Double, estimated: Bool = false) {
        self.elapsedMs = elapsedMs
        self.value = value
        self.estimated = estimated
    }
}

public struct ChartRange: Equatable, Sendable {
    public let low: Double
    public let high: Double

    public init(low: Double, high: Double) {
        self.low = low
        self.high = high
    }
}

public struct MetricChartSeries: Equatable, Sendable {
    public let metric: ComparisonMetric
    public let current: [[ChartValue]]
    public let reference: [[ChartValue]]
    public let range: ChartRange
    public let step: Double

    public init(
        metric: ComparisonMetric,
        current: [[ChartValue]],
        reference: [[ChartValue]],
        range: ChartRange,
        step: Double
    ) {
        self.metric = metric
        self.current = current
        self.reference = reference
        self.range = range
        self.step = step
    }
}

public struct ComparisonChartData: Equatable, Sendable {
    public let series: [MetricChartSeries]
    public let observedThroughMs: Int64?
    public let timeStartMs: Int64
    public let timeEndMs: Int64
    public let waterResetsMs: [Int64]
    public let referenceWaterResetsMs: [Int64]
    public let stageMarkersMs: [Int64]
    public let referenceStageMarkersMs: [Int64]

    public var hasAlignedSamples: Bool {
        series.contains { !$0.current.isEmpty || !$0.reference.isEmpty }
    }

    public var availableMetrics: [ComparisonMetric] {
        series.map(\.metric)
    }

    public init(
        series: [MetricChartSeries],
        observedThroughMs: Int64?,
        timeStartMs: Int64 = 0,
        timeEndMs: Int64,
        waterResetsMs: [Int64],
        referenceWaterResetsMs: [Int64],
        stageMarkersMs: [Int64] = [],
        referenceStageMarkersMs: [Int64] = []
    ) {
        self.series = series
        self.observedThroughMs = observedThroughMs
        self.timeStartMs = timeStartMs
        self.timeEndMs = timeEndMs
        self.waterResetsMs = waterResetsMs
        self.referenceWaterResetsMs = referenceWaterResetsMs
        self.stageMarkersMs = stageMarkersMs
        self.referenceStageMarkersMs = referenceStageMarkersMs
    }

    public func series(for metric: ComparisonMetric) -> MetricChartSeries? {
        series.first { $0.metric == metric }
    }
}

/// Display-only axis arithmetic mirroring upstream `ChartAxisScale.kt`.
public enum ChartAxisScale {
    private static let niceMantissas: [Double] = [1, 2, 2.5, 5, 10]
    private static let niceTimeStepsSeconds: [Int] = [1, 2, 5, 10, 15, 20, 30, 60]

    public struct YAxis: Equatable, Sendable {
        public let range: ChartRange
        public let step: Double

        public init(range: ChartRange, step: Double) {
            self.range = range
            self.step = step
        }
    }

    public struct TimeAxis: Equatable, Sendable {
        public let endMs: Int64
        public let stepMs: Int64
        public let majorTicks: [Int64]
        public let minorTicks: [Int64]

        public init(endMs: Int64, stepMs: Int64, majorTicks: [Int64], minorTicks: [Int64]) {
            self.endMs = endMs
            self.stepMs = stepMs
            self.majorTicks = majorTicks
            self.minorTicks = minorTicks
        }
    }

    public static func niceStep(_ rawStep: Double) -> Double {
        guard rawStep.isFinite else { return 1.0 }
        let safeRaw = max(rawStep, 1e-6)
        var exponent = Int(floor(log10(safeRaw)))
        while exponent <= 308 {
            let scale = pow(10.0, Double(exponent))
            if let match = niceMantissas.map({ $0 * scale }).first(where: { $0.isFinite && $0 >= safeRaw }) {
                return match
            }
            exponent += 1
        }
        return safeRaw
    }

    public static func yAxis(low: Double, high: Double, targetDivisions: Int = 5) -> YAxis {
        let divisionsLimit = max(targetDivisions, 2)
        guard low.isFinite, high.isFinite else {
            return YAxis(range: ChartRange(low: 0, high: Double(divisionsLimit)), step: 1.0)
        }
        let observedLow = min(low, high)
        let observedHigh = max(low, high)
        let span = observedHigh - observedLow
        guard span.isFinite else {
            return YAxis(range: ChartRange(low: 0, high: Double(divisionsLimit)), step: 1.0)
        }
        if span <= 0 {
            let pad = max(abs(observedLow) * 0.1, 1.0)
            let paddedLow = observedLow - pad
            let paddedHigh = observedHigh + pad
            guard paddedLow.isFinite, paddedHigh.isFinite, (paddedHigh - paddedLow).isFinite else {
                return YAxis(range: ChartRange(low: 0, high: Double(divisionsLimit)), step: 1.0)
            }
            return yAxis(low: paddedLow, high: paddedHigh, targetDivisions: divisionsLimit)
        }
        var step = niceStep(span / Double(divisionsLimit))
        for _ in 0..<16 {
            let niceLow = noNegativeZero(floor(observedLow / step) * step)
            let niceHigh = noNegativeZero(ceil(observedHigh / step) * step)
            let rawDivisions = (niceHigh - niceLow) / step
            guard niceLow.isFinite, niceHigh.isFinite, rawDivisions.isFinite else { break }
            let divisions = Int(rawDivisions.rounded())
            if (2...(divisionsLimit + 1)).contains(divisions) {
                return YAxis(range: ChartRange(low: niceLow, high: niceHigh), step: step)
            }
            step = divisions > divisionsLimit ? nextNiceStep(step) : previousNiceStep(step)
        }
        let padded = max(abs(observedLow), abs(observedHigh)) * 0.25
        let fallbackLow = noNegativeZero(observedLow - padded)
        let fallbackHigh = noNegativeZero(observedHigh + padded)
        return YAxis(
            range: ChartRange(low: fallbackLow, high: fallbackHigh),
            step: (fallbackHigh - fallbackLow) / Double(divisionsLimit)
        )
    }

    public static func niceTimeStepMs(spanMs: Int64, targetDivisions: Int = 6) -> Int64 {
        let safeSpan = max(spanMs, 1)
        let safeDivisions = max(targetDivisions, 1)
        let rawSeconds = Double(safeSpan) / 1000.0 / Double(safeDivisions)
        let seconds = niceTimeStepsSeconds.first(where: { Double($0) >= rawSeconds })
            ?? Int(ceil(rawSeconds / 60.0) * 60.0)
        return Int64(max(seconds, 1)) * 1_000
    }

    public static func timeAxis(timeEndMs: Int64, targetDivisions: Int = 6, roundUp: Bool = false) -> TimeAxis {
        let span = max(timeEndMs, 1_000)
        let step = niceTimeStepMs(spanMs: span, targetDivisions: targetDivisions)
        let end = roundUp ? Int64(ceil(Double(span) / Double(step))) * step : span
        var major: [Int64] = []
        var tick: Int64 = 0
        while tick <= end {
            major.append(tick)
            tick += step
        }
        if major.last != end {
            major.append(end)
        }
        var minor: [Int64] = []
        let halfStep = step / 2
        var half = halfStep
        while halfStep > 0 && half < end {
            if half % step != 0 {
                minor.append(half)
            }
            half += halfStep
        }
        return TimeAxis(endMs: end, stepMs: step, majorTicks: major, minorTicks: minor)
    }

    private static func nextNiceStep(_ step: Double) -> Double {
        niceStep(step * 1.01)
    }

    private static func previousNiceStep(_ step: Double) -> Double {
        guard step.isFinite else { return 1.0 }
        let boundary = step - step * 1e-4
        let exponent = Int(floor(log10(max(step, 1e-6))))
        let scale = pow(10.0, Double(exponent))
        if let match = niceMantissas.map({ $0 * scale }).last(where: { $0 < boundary }) {
            return match
        }
        let lowerScale = pow(10.0, Double(exponent - 1))
        return niceMantissas.map { $0 * lowerScale }.last(where: { $0 < boundary }) ?? (step / 10.0)
    }

    static func noNegativeZero(_ value: Double) -> Double {
        value == 0 ? 0 : value
    }
}

/// Display-only timeline alignment mirroring upstream `ExtractionReference.kt`.
public enum ExtractionReference {
    public enum AlignmentError: Error, Equatable, Sendable {
        case invalidTimeline
    }

    public struct Timeline: Equatable, Sendable {
        public let points: [ShotPoint]
        public let observedOrigin: Bool

        public init(points: [ShotPoint], observedOrigin: Bool) {
            self.points = points
            self.observedOrigin = observedOrigin
        }
    }

    public static func validate(_ samples: [ShotPoint]) throws {
        guard samples.allSatisfy({ $0.elapsedMs >= 0 }) else {
            throw AlignmentError.invalidTimeline
        }
        for idx in samples.indices.dropFirst() where samples[idx].elapsedMs <= samples[idx - 1].elapsedMs {
            throw AlignmentError.invalidTimeline
        }
    }

    public static func align(_ raw: [ShotPoint]) throws -> Timeline {
        try validate(raw)
        guard !raw.isEmpty else {
            return Timeline(points: [], observedOrigin: false)
        }
        let actual = raw.first { $0.brewing == true }
        guard let origin = actual?.elapsedMs ?? raw.first(where: { $0.brewing == nil })?.elapsedMs else {
            return Timeline(points: [], observedOrigin: false)
        }
        let shifted = raw.lazy.filter { $0.elapsedMs >= origin }.map { point in
            ShotPoint(
                elapsedMs: point.elapsedMs - origin,
                pressureTenthsBar: point.pressureTenthsBar,
                machineFlowTenthsMlPerSecond: point.machineFlowTenthsMlPerSecond,
                waterTenthsMl: point.waterTenthsMl,
                temperatureHundredthsC: point.temperatureHundredthsC,
                weightHundredthsGram: point.weightHundredthsGram,
                scaleFlowHundredths: point.scaleFlowHundredths,
                brewing: point.brewing,
                statusBits: point.statusBits,
                beverageHundredthsGram: point.beverageHundredthsGram,
                beverageSource: point.beverageSource,
                beverageSegmentId: point.beverageSegmentId,
                brewCompensationTenthsC: point.brewCompensationTenthsC,
                leverOpeningPercent: point.leverOpeningPercent
            )
        }
        return Timeline(points: Array(shifted), observedOrigin: actual != nil)
    }

    /// Aligns raw shot stage-transition marker timestamps to the same extraction origin as `align(_:)`
    /// (first `brewing == true` sample, falling back to first `brewing == nil` sample), returning
    /// deduplicated ascending `>= 0` elapsed ms markers for overlay vertical lines.
    public static func alignMarkers(
        raw: [ShotPoint],
        markersMs: [Int64]
    ) -> [Int64] {
        guard !raw.isEmpty, !markersMs.isEmpty else { return [] }
        guard let origin = raw.first(where: { $0.brewing == true })?.elapsedMs
            ?? raw.first(where: { $0.brewing == nil })?.elapsedMs else {
            return []
        }
        var seen = Set<Int64>()
        var aligned: [Int64] = []
        aligned.reserveCapacity(markersMs.count)
        for ms in markersMs {
            let shifted = ms - origin
            guard shifted >= 0 else { continue }
            if seen.insert(shifted).inserted {
                aligned.append(shifted)
            }
        }
        aligned.sort()
        return aligned
    }

    /// Aligns persisted `ShotStageMarker` metadata to the same extraction origin as `align(_:)`,
    /// returning deduplicated ascending `>= 0` markers suitable for labeled overlay vertical lines.
    public static func alignStageMarkers(
        raw: [ShotPoint],
        markers: [ShotStageMarker]
    ) -> [ShotStageMarker] {
        guard !raw.isEmpty, !markers.isEmpty else { return [] }
        guard let origin = raw.first(where: { $0.brewing == true })?.elapsedMs
            ?? raw.first(where: { $0.brewing == nil })?.elapsedMs else {
            return []
        }
        let sorted = markers.sorted { lhs, rhs in
            lhs.elapsedMs != rhs.elapsedMs ? lhs.elapsedMs < rhs.elapsedMs : lhs.stageNumber < rhs.stageNumber
        }
        var seen = Set<Int64>()
        var aligned: [ShotStageMarker] = []
        aligned.reserveCapacity(sorted.count)
        for marker in sorted {
            let shifted = marker.elapsedMs - origin
            guard shifted >= 0, marker.stageNumber >= 1 else { continue }
            if seen.insert(shifted).inserted {
                aligned.append(
                    ShotStageMarker(
                        stageNumber: marker.stageNumber,
                        elapsedMs: shifted,
                        summary: marker.summary
                    )
                )
            }
        }
        return aligned
    }
}

/// Pure dual-shot projection across saved comparison metrics (including `waterFlow` and
/// on-demand `leverOpening`) with zero interpolation.
public enum ComparisonChartProjection {
    public static let maxGapMs: Int64 = 1_500

    public static func build(
        points: [ShotPoint],
        reference: [ShotPoint],
        stageMarkersMs: [Int64] = [],
        referenceStageMarkersMs: [Int64] = []
    ) throws -> ComparisonChartData {
        try ExtractionReference.validate(points)
        try ExtractionReference.validate(reference)

        var builtSeries: [MetricChartSeries] = []
        builtSeries.reserveCapacity(ComparisonMetric.allCases.count)

        for metric in ComparisonMetric.allCases {
            let current = segments(for: points, metric: metric)
            let historic = segments(for: reference, metric: metric)
            if metric.isOnDemand && current.isEmpty && historic.isEmpty {
                continue
            }
            let values = (current + historic).flatMap { $0 }.map(\.value)
            let axis = axis(for: metric, values: values)
            builtSeries.append(
                MetricChartSeries(
                    metric: metric,
                    current: current,
                    reference: historic,
                    range: axis.range,
                    step: axis.step
                )
            )
        }

        let observedThrough = points.last?.elapsedMs
        let referenceEnd = reference.last?.elapsedMs ?? 0
        let rawEnd = max(1_000, max(observedThrough ?? 0, referenceEnd))
        let timeEnd = ChartAxisScale.timeAxis(timeEndMs: rawEnd, roundUp: true).endMs

        return ComparisonChartData(
            series: builtSeries,
            observedThroughMs: observedThrough,
            timeStartMs: 0,
            timeEndMs: timeEnd,
            waterResetsMs: waterResets(in: points),
            referenceWaterResetsMs: waterResets(in: reference),
            stageMarkersMs: stageMarkersMs,
            referenceStageMarkersMs: referenceStageMarkersMs
        )
    }

    private static func axis(for metric: ComparisonMetric, values: [Double]) -> ChartAxisScale.YAxis {
        if metric == .leverOpening {
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20)
        }
        var low: Double
        var high: Double
        if values.isEmpty {
            low = metric.emptyLow
            high = metric.emptyHigh
        } else {
            low = values.min() ?? metric.emptyLow
            high = values.max() ?? metric.emptyHigh
            if metric.anchorZero {
                low = min(low, 0)
                high = max(high, 0)
            }
            if high - low < metric.minSpan {
                if metric.anchorZero {
                    high = low + metric.minSpan
                } else {
                    let center = (low + high) / 2.0
                    low = center - metric.minSpan / 2.0
                    high = center + metric.minSpan / 2.0
                }
            }
        }
        return ChartAxisScale.yAxis(low: low, high: high, targetDivisions: 5)
    }

    private static func waterResets(in samples: [ShotPoint]) -> [Int64] {
        var resets: [Int64] = []
        for idx in samples.indices.dropFirst() where samples[idx].waterTenthsMl < samples[idx - 1].waterTenthsMl {
            resets.append(samples[idx].elapsedMs)
        }
        return resets
    }

    private static func metricValue(for point: ShotPoint, metric: ComparisonMetric) -> Double? {
        switch metric {
        case .pressure:
            return point.chartPressureBar
        case .water:
            return Double(point.waterTenthsMl) / 10.0
        case .waterFlow:
            return point.chartWaterFlowMlPerSecond
        case .temperature:
            return point.displayTemperatureC
        case .weight:
            return point.weightHundredthsGram.map { Double($0) / 100.0 }
        case .yield:
            return point.beverageHundredthsGram.map { Double($0) / 100.0 }
        case .leverOpening:
            return point.chartLeverOpeningPercent
        }
    }

    private static func segments(for samples: [ShotPoint], metric: ComparisonMetric) -> [[ChartValue]] {
        var result: [[ChartValue]] = []
        var active: [ChartValue] = []
        var previous: ShotPoint?

        for point in samples {
            guard let actual = metricValue(for: point, metric: metric) else {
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
                let brokeYieldSegment = metric == .yield && point.beverageSegmentId != prior.beverageSegmentId
                if brokeGap || brokeWaterReset || brokeYieldSegment {
                    if !active.isEmpty {
                        result.append(active)
                        active.removeAll(keepingCapacity: true)
                    }
                }
            }
            let estimated = metric == .yield && point.beverageSource == .estimated
            active.append(ChartValue(elapsedMs: point.elapsedMs, value: actual, estimated: estimated))
            previous = point
        }
        if !active.isEmpty {
            result.append(active)
        }
        return result
    }
}

/// Pure inspection math mirroring upstream `ChartScrubMath`.
/// Only actual observations are reported; values are never interpolated across gaps or past cup ends.
public enum ChartScrubMath {
    public static let maxSnapGapMs: Int64 = 1_500
    public static let maxEdgeToleranceMs: Int64 = 300
    private static let posix = Locale(identifier: "en_US_POSIX")

    public struct ComparisonSnapshot: Equatable, Sendable {
        public let targetMs: Int64
        public let first: ChartValue?
        public let second: ChartValue?
        public let delta: Double?

        public init(targetMs: Int64, first: ChartValue?, second: ChartValue?, delta: Double?) {
            self.targetMs = targetMs
            self.first = first
            self.second = second
            self.delta = delta
        }
    }

    public struct TooltipPlacement: Equatable, Sendable {
        public let left: Double
        public let top: Double
        public let right: Double
        public let bottom: Double
        public let columns: Int

        public var width: Double { right - left }
        public var height: Double { bottom - top }

        public init(left: Double, top: Double, right: Double, bottom: Double, columns: Int) {
            self.left = left
            self.top = top
            self.right = right
            self.bottom = bottom
            self.columns = columns
        }
    }

    public static func timeForX(
        _ x: Double,
        plotLeft: Double,
        plotRight: Double,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) -> Int64 {
        let width = max(plotRight - plotLeft, 1.0)
        let span = max(timeEndMs - timeStartMs, 1)
        let fraction = min(max((x - plotLeft) / width, 0.0), 1.0)
        return timeStartMs + Int64(fraction * Double(span))
    }

    public static func xForTime(
        _ timeMs: Int64,
        plotLeft: Double,
        plotRight: Double,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) -> Double {
        let span = max(timeEndMs - timeStartMs, 1)
        return plotLeft + (plotRight - plotLeft) * (Double(timeMs - timeStartMs) / Double(span))
    }

    public static func yForValue(_ value: Double, range: ChartRange, plotTop: Double, plotBottom: Double) -> Double {
        let rawSpan = range.high - range.low
        let span = rawSpan > 0 ? rawSpan : 1.0
        return plotBottom - (plotBottom - plotTop) * ((value - range.low) / span)
    }

    public static func nearestIndex(in points: [ShotPoint], targetMs: Int64) -> Int? {
        guard !points.isEmpty else { return nil }
        let clamped = max(targetMs, 0)
        var low = 0
        var high = points.count
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].elapsedMs < clamped {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return 0 }
        if low == points.count { return points.count - 1 }
        return (clamped - points[low - 1].elapsedMs) <= (points[low].elapsedMs - clamped) ? (low - 1) : low
    }

    public static func snapComparisonTime(first: [ShotPoint], second: [ShotPoint], targetMs: Int64) -> Int64? {
        let firstTime = nearestIndex(in: first, targetMs: targetMs).map { first[$0].elapsedMs }
        let secondTime = nearestIndex(in: second, targetMs: targetMs).map { second[$0].elapsedMs }
        switch (firstTime, secondTime) {
        case (nil, let s): return s
        case (let f, nil): return f
        case (let f?, let s?):
            return abs(f - targetMs) <= abs(s - targetMs) ? f : s
        }
    }

    public static func nearestSeriesValue(
        segments: [[ChartValue]],
        targetMs: Int64,
        maxGapMs: Int64 = maxSnapGapMs,
        edgeToleranceMs: Int64 = maxEdgeToleranceMs
    ) -> ChartValue? {
        let edge = min(max(edgeToleranceMs, 0), maxGapMs)
        var best: ChartValue?
        var bestDiff = Int64.max
        for segment in segments {
            guard let firstMs = segment.first?.elapsedMs, let lastMs = segment.last?.elapsedMs else {
                continue
            }
            if targetMs < firstMs - edge || targetMs > lastMs + edge {
                continue
            }
            guard let candidate = nearestInSegment(segment, targetMs: targetMs) else { continue }
            let diff = abs(candidate.elapsedMs - targetMs)
            let limit = (targetMs < firstMs || targetMs > lastMs) ? edge : maxGapMs
            if diff <= limit && diff < bestDiff {
                bestDiff = diff
                best = candidate
            }
        }
        return best
    }

    private static func nearestInSegment(_ segment: [ChartValue], targetMs: Int64) -> ChartValue? {
        guard !segment.isEmpty else { return nil }
        var low = 0
        var high = segment.count
        while low < high {
            let mid = low + (high - low) / 2
            if segment[mid].elapsedMs < targetMs {
                low = mid + 1
            } else {
                high = mid
            }
        }
        if low == 0 { return segment.first }
        if low == segment.count { return segment.last }
        let prev = segment[low - 1]
        let next = segment[low]
        return (targetMs - prev.elapsedMs) <= (next.elapsedMs - targetMs) ? prev : next
    }

    public static func buildComparisonSnapshot(
        series: MetricChartSeries?,
        targetMs: Int64,
        maxGapMs: Int64 = maxSnapGapMs,
        edgeToleranceMs: Int64 = maxEdgeToleranceMs
    ) -> ComparisonSnapshot {
        let first = series.flatMap {
            nearestSeriesValue(
                segments: $0.current,
                targetMs: targetMs,
                maxGapMs: maxGapMs,
                edgeToleranceMs: edgeToleranceMs
            )
        }
        let second = series.flatMap {
            nearestSeriesValue(
                segments: $0.reference,
                targetMs: targetMs,
                maxGapMs: maxGapMs,
                edgeToleranceMs: edgeToleranceMs
            )
        }
        let delta: Double?
        if let first, let second {
            delta = first.value - second.value
        } else {
            delta = nil
        }
        return ComparisonSnapshot(targetMs: targetMs, first: first, second: second, delta: delta)
    }

    public static func formatMetricValue(
        _ metric: ComparisonMetric,
        value: Double?,
        estimated: Bool = false,
        unit: String? = nil
    ) -> String {
        guard let value else { return "—" }
        if metric == .leverOpening {
            let clamped = min(max(Int(value.rounded()), 0), 100)
            return "\(clamped)%"
        }
        let prefix = estimated ? "≈ " : ""
        let format = metric.scrubDecimals == 2 ? "%.2f" : "%.1f"
        let resolvedUnit = unit ?? metric.unit
        return "\(prefix)\(String(format: format, locale: posix, value)) \(resolvedUnit)"
    }

    public static func formatDelta(_ metric: ComparisonMetric, delta: Double) -> String {
        if metric == .leverOpening {
            let rounded = Int(delta.rounded())
            return rounded == 0 ? "0%" : String(format: "%+d%%", locale: posix, rounded)
        }
        let twoDecimals = metric.scrubDecimals == 2
        let halfStep = twoDecimals ? 0.005 : 0.05
        if abs(delta) < halfStep {
            return "\(twoDecimals ? "0.00" : "0.0") \(metric.unit)"
        }
        let format = twoDecimals ? "%+.2f" : "%+.1f"
        return "\(String(format: format, locale: posix, delta)) \(metric.unit)"
    }

    public static func formatSeconds(_ ms: Int64) -> String {
        String(format: "%.1f s", locale: posix, Double(ms) / 1000.0)
    }

    public static func splitTwoColumns(
        innerWidth: Double,
        leftMeasured: Double,
        rightMeasured: Double
    ) -> (Double, Double) {
        let safeInner = max(innerWidth, 2.0)
        let safeLeft = max(leftMeasured, 0.0)
        let safeRight = max(rightMeasured, 0.0)
        let total = safeLeft + safeRight
        if total <= 0 {
            let half = safeInner / 2.0
            return (half, safeInner - half)
        }
        let leftWidth: Double
        if total <= safeInner {
            leftWidth = safeLeft + (safeInner - total) / 2.0
        } else {
            leftWidth = min(max(safeInner * (safeLeft / total), 1.0), safeInner - 1.0)
        }
        return (leftWidth, max(safeInner - leftWidth, 1.0))
    }

    public static func placeTooltip(
        crosshairX: Double,
        plotLeft: Double,
        plotTop: Double,
        plotRight: Double,
        plotBottom: Double,
        singleColWidth: Double,
        singleColHeight: Double,
        twoColWidth: Double,
        twoColHeight: Double,
        margin: Double,
        gapFromLine: Double
    ) -> TooltipPlacement {
        let availableWidth = max(plotRight - plotLeft - margin * 2.0, 1.0)
        let availableHeight = max(plotBottom - plotTop - margin * 2.0, 1.0)
        let useTwoCol = singleColHeight > availableHeight && twoColHeight < singleColHeight && twoColWidth <= availableWidth
        let cardWidth = min(useTwoCol ? twoColWidth : singleColWidth, availableWidth)
        let cardHeight = min(useTwoCol ? twoColHeight : singleColHeight, availableHeight)
        let preferRight = crosshairX < (plotLeft + plotRight) / 2.0
        let rightX = crosshairX + gapFromLine
        let leftX = crosshairX - gapFromLine - cardWidth
        let rawLeft: Double
        if preferRight && rightX + cardWidth <= plotRight - margin {
            rawLeft = rightX
        } else if !preferRight && leftX >= plotLeft + margin {
            rawLeft = leftX
        } else if rightX + cardWidth <= plotRight - margin {
            rawLeft = rightX
        } else if leftX >= plotLeft + margin {
            rawLeft = leftX
        } else {
            rawLeft = (plotLeft + plotRight - cardWidth) / 2.0
        }
        let maxLeft = max(plotRight - margin - cardWidth, plotLeft + margin)
        let clampedLeft = min(max(rawLeft, plotLeft + margin), maxLeft)
        let maxTop = max(plotBottom - margin - cardHeight, plotTop + margin)
        let clampedTop = min(plotTop + margin, maxTop)
        return TooltipPlacement(
            left: clampedLeft,
            top: clampedTop,
            right: clampedLeft + cardWidth,
            bottom: clampedTop + cardHeight,
            columns: useTwoCol ? 2 : 1
        )
    }
}

/// Summary of recorded comparison evidence only; never uses chart interpolation or raw scale readings.
public enum ComparisonDifferences {
    public enum Metric: String, CaseIterable, Equatable, Hashable, Sendable {
        case pressure
        case water
        case temperature
        case netWeight

        public var decimals: Int {
            self == .netWeight ? 2 : 1
        }
    }

    public enum Unavailable: String, Equatable, Hashable, Sendable {
        case notEnded
        case noSamples
        case noBrewing
        case waterReset
        case noNetWeight
        case estimated
        case netSegments
    }

    public enum Reading: Equatable, Hashable, Sendable {
        case value(Int64)
        case missing(Unavailable)
    }

    public struct Difference: Equatable, Sendable {
        public let firstHigher: Bool
        public let displayUnits: Int64

        public init(firstHigher: Bool, displayUnits: Int64) {
            self.firstHigher = firstHigher
            self.displayUnits = displayUnits
        }
    }

    public static func difference(_ first: Reading, _ second: Reading) -> Difference? {
        guard case .value(let firstUnits) = first, case .value(let secondUnits) = second else {
            return nil
        }
        return Difference(
            firstHigher: firstUnits > secondUnits,
            displayUnits: abs(firstUnits - secondUnits)
        )
    }

    public static func summarize(status: ShotStatus, points: [ShotPoint]) -> [Metric: Reading] {
        func missing(_ reason: Unavailable) -> [Metric: Reading] {
            Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0, .missing(reason)) })
        }

        guard status == .ended else { return missing(.notEnded) }
        guard !points.isEmpty else { return missing(.noSamples) }
        guard let start = points.firstIndex(where: { $0.brewing == true }) else {
            return missing(.noBrewing)
        }

        let fromStart = Array(points[start...])
        let brewing = fromStart.filter { $0.brewing == true }
        guard let endpoint = fromStart.last else { return missing(.noSamples) }

        let pressure: Reading
        let temperature: Reading
        if brewing.count < 2 {
            pressure = .missing(.noBrewing)
            temperature = .missing(.noBrewing)
        } else {
            pressure = .value(Int64(brewing.map(\.pressureTenthsBar).max() ?? 0))
            let sortedTemps = brewing.map(\.displayTemperatureHundredthsC).sorted()
            let mid = sortedTemps.count / 2
            let median: Double
            if sortedTemps.count % 2 == 0 {
                median = Double(Int64(sortedTemps[mid - 1]) + Int64(sortedTemps[mid])) / 2.0
            } else {
                median = Double(sortedTemps[mid])
            }
            // Match JVM Math.round(x) = floor(x + 0.5).
            temperature = .value(Int64((median / 10.0 + 0.5).rounded(.down)))
        }

        let hasNegativeWater = fromStart.contains { $0.waterTenthsMl < 0 }
        let hasWaterDrop = fromStart.indices.dropFirst().contains { idx in
            fromStart[idx].waterTenthsMl < fromStart[idx - 1].waterTenthsMl
        }
        let water: Reading = (hasNegativeWater || hasWaterDrop)
            ? .missing(.waterReset)
            : .value(Int64(endpoint.waterTenthsMl))

        let netWeight: Reading
        if fromStart.contains(where: { ($0.beverageSegmentId ?? 0) > 0 }) {
            // Even if earlier readings disappeared, a positive segment ID proves a reset or source change.
            netWeight = .missing(.netSegments)
        } else if let net = endpoint.beverageHundredthsGram, endpoint.beverageSegmentId != nil {
            switch endpoint.beverageSource {
            case .estimated:
                netWeight = .missing(.estimated)
            case .confirmed:
                netWeight = .value(Int64(net))
            case nil:
                netWeight = .missing(.noNetWeight)
            }
        } else {
            netWeight = .missing(.noNetWeight)
        }

        return [
            .pressure: pressure,
            .water: water,
            .temperature: temperature,
            .netWeight: netWeight,
        ]
    }
}
