import Foundation
import HoyiData

/// Display-only metric taxonomy for the 6-curve live & historical chart plus the dynamic
/// monochrome left-lever opening overlay (`.leverOpening`, 0..100%, no physical Y axis).
public enum LiveChartMetric: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case pressure = "PRESSURE"
    case water = "WATER"
    case weight = "WEIGHT"
    case yield = "YIELD"
    case temperature = "TEMPERATURE"
    case flow = "FLOW"
    case waterFlow = "WATER_FLOW"
    case leverOpening = "LEVER_OPENING"

    public var id: String { rawValue }

    public var unit: String {
        switch self {
        case .pressure: return "bar"
        case .water: return "ml"
        case .weight, .yield: return "g"
        case .temperature: return "°C"
        case .flow: return "g/s"
        case .waterFlow: return "mL/s"
        case .leverOpening: return "%"
        }
    }

    public var minSpan: Double {
        switch self {
        case .pressure: return 4.0
        case .water, .weight, .yield: return 10.0
        case .temperature: return 5.0
        case .flow, .waterFlow: return 2.0
        case .leverOpening: return 100.0
        }
    }

    public var initialLow: Double {
        self == .temperature ? 90.0 : 0.0
    }

    public var initialHigh: Double {
        switch self {
        case .pressure: return 2.0
        case .water, .weight, .yield: return 10.0
        case .temperature: return 95.0
        case .flow, .waterFlow: return 1.0
        case .leverOpening: return 100.0
        }
    }

    public var emptyLow: Double {
        self == .temperature ? 88.0 : 0.0
    }

    public var emptyHigh: Double {
        switch self {
        case .pressure: return 10.0
        case .water, .weight, .yield: return 40.0
        case .temperature: return 98.0
        case .flow, .waterFlow: return 4.0
        case .leverOpening: return 100.0
        }
    }

    public var anchorZero: Bool {
        self != .temperature
    }

    public var isFlowMetric: Bool {
        self == .flow || self == .waterFlow
    }

    /// Left-lever opening renders full-height `[0, 100]%` and never occupies a physical Y axis.
    public var ownsPhysicalYAxis: Bool {
        self != .leverOpening
    }

    /// The 6 user-selectable live curves (persisted under `chart_series.visible`).
    public static let selectableLiveMetrics: [LiveChartMetric] = [
        .pressure,
        .water,
        .waterFlow,
        .flow,
        .temperature,
        .yield,
    ]

    /// Default 4 enabled curves (`waterFlow` and `yield` default off).
    public static let defaultLiveMetrics: [LiveChartMetric] = [
        .pressure,
        .water,
        .flow,
        .temperature,
    ]

    /// Established 4 baseline historical metrics.
    public static let historicalMetrics: [LiveChartMetric] = [
        .pressure,
        .water,
        .weight,
        .temperature,
    ]
}

/// Layer-2 chart theme tokens & 4-quadrant (Studio/Classic × Light/Dark) semantic curve palette
/// mirroring upstream `ChartThemeTokens` (`ExtractionHistoryVisualStyle.kt`) and `CurveEditorColors.kt`.
public struct ChartThemeTokens: Equatable, Sendable {
    public struct CurveEditorPalette: Equatable, Sendable {
        public let pressureFill: HoyiColorHex
        public let flowFill: HoyiColorHex
        public let pressureInk: HoyiColorHex
        public let flowInk: HoyiColorHex
        public let pressureTint: HoyiColorHex
        public let flowTint: HoyiColorHex

        public init(
            pressureFill: HoyiColorHex,
            flowFill: HoyiColorHex,
            pressureInk: HoyiColorHex,
            flowInk: HoyiColorHex,
            pressureTint: HoyiColorHex,
            flowTint: HoyiColorHex
        ) {
            self.pressureFill = pressureFill
            self.flowFill = flowFill
            self.pressureInk = pressureInk
            self.flowInk = flowInk
            self.pressureTint = pressureTint
            self.flowTint = flowTint
        }

        public func fill(isFlow: Bool) -> HoyiColorHex { isFlow ? flowFill : pressureFill }
        public func ink(isFlow: Bool) -> HoyiColorHex { isFlow ? flowInk : pressureInk }
        public func tint(isFlow: Bool) -> HoyiColorHex { isFlow ? flowTint : pressureTint }

        public static func resolve(dark: Bool) -> CurveEditorPalette {
            CurveEditorPalette(
                pressureFill: HoyiColorHex(dark ? "#245C9D" : "#176BD1"),
                flowFill: HoyiColorHex(dark ? "#006A82" : "#00758F"),
                pressureInk: HoyiColorHex(dark ? "#A9CDFF" : "#125FB8"),
                flowInk: HoyiColorHex(dark ? "#4AC3D4" : "#006880"),
                pressureTint: HoyiColorHex(dark ? "#1B314C" : "#EAF2FF"),
                flowTint: HoyiColorHex(dark ? "#143139" : "#E4F4F8")
            )
        }
    }

    public static let leverOpeningStrokeOpacity: Double = 0.88
    public static let leverOpeningPillInterpolationMs: Int64 = 180

    public let livePlotCanvas: HoyiColorHex
    /// `nil` in Studio style to preserve the frameless outer plot aesthetic.
    public let livePlotFrame: HoyiColorHex?
    public let liveAxisStroke: HoyiColorHex
    public let liveGridMajor: HoyiColorHex
    public let liveGridMinor: HoyiColorHex
    public let embeddedChartSurface: HoyiColorHex
    public let embeddedAxisStroke: HoyiColorHex
    public let embeddedGridMajor: HoyiColorHex
    public let embeddedGridMinor: HoyiColorHex
    public let auxSurface: HoyiColorHex
    public let auxAxisStroke: HoyiColorHex
    public let auxGridMajor: HoyiColorHex
    public let auxGridMinor: HoyiColorHex
    public let secondaryTickAlpha: Double
    public let secondaryCaptionAlpha: Double
    public let primaryTickAlpha: Double

    public init(
        livePlotCanvas: HoyiColorHex,
        livePlotFrame: HoyiColorHex?,
        liveAxisStroke: HoyiColorHex,
        liveGridMajor: HoyiColorHex,
        liveGridMinor: HoyiColorHex,
        embeddedChartSurface: HoyiColorHex,
        embeddedAxisStroke: HoyiColorHex,
        embeddedGridMajor: HoyiColorHex,
        embeddedGridMinor: HoyiColorHex,
        auxSurface: HoyiColorHex,
        auxAxisStroke: HoyiColorHex,
        auxGridMajor: HoyiColorHex,
        auxGridMinor: HoyiColorHex,
        secondaryTickAlpha: Double,
        secondaryCaptionAlpha: Double,
        primaryTickAlpha: Double
    ) {
        self.livePlotCanvas = livePlotCanvas
        self.livePlotFrame = livePlotFrame
        self.liveAxisStroke = liveAxisStroke
        self.liveGridMajor = liveGridMajor
        self.liveGridMinor = liveGridMinor
        self.embeddedChartSurface = embeddedChartSurface
        self.embeddedAxisStroke = embeddedAxisStroke
        self.embeddedGridMajor = embeddedGridMajor
        self.embeddedGridMinor = embeddedGridMinor
        self.auxSurface = auxSurface
        self.auxAxisStroke = auxAxisStroke
        self.auxGridMajor = auxGridMajor
        self.auxGridMinor = auxGridMinor
        self.secondaryTickAlpha = secondaryTickAlpha
        self.secondaryCaptionAlpha = secondaryCaptionAlpha
        self.primaryTickAlpha = primaryTickAlpha
    }

    public static func resolve(studio: Bool, dark: Bool) -> ChartThemeTokens {
        switch (studio, dark) {
        case (true, true):
            return ChartThemeTokens(
                livePlotCanvas: HoyiColorHex("#000000"),
                livePlotFrame: nil,
                liveAxisStroke: HoyiColorHex("#62626C"),
                liveGridMajor: HoyiColorHex("#2E2E34"),
                liveGridMinor: HoyiColorHex("#26262B"),
                embeddedChartSurface: HoyiColorHex("#000000"),
                embeddedAxisStroke: HoyiColorHex("#9A9AA0"),
                embeddedGridMajor: HoyiColorHex("#34343B"),
                embeddedGridMinor: HoyiColorHex("#2C2C32"),
                auxSurface: HoyiColorHex("#161618"),
                auxAxisStroke: HoyiColorHex("#686872"),
                auxGridMajor: HoyiColorHex("#3A3A42"),
                auxGridMinor: HoyiColorHex("#303037"),
                secondaryTickAlpha: 204.0 / 255.0,
                secondaryCaptionAlpha: 220.0 / 255.0,
                primaryTickAlpha: 240.0 / 255.0
            )
        case (true, false):
            return ChartThemeTokens(
                livePlotCanvas: HoyiColorHex("#F2F2EF"),
                livePlotFrame: nil,
                liveAxisStroke: HoyiColorHex("#8A8A8E"),
                liveGridMajor: HoyiColorHex("#D0D0CA"),
                liveGridMinor: HoyiColorHex("#D5D5CE"),
                embeddedChartSurface: HoyiColorHex("#F2F2EF"),
                embeddedAxisStroke: HoyiColorHex("#66666B"),
                embeddedGridMajor: HoyiColorHex("#D0D0CA"),
                embeddedGridMinor: HoyiColorHex("#DADAD4"),
                auxSurface: HoyiColorHex("#FFFFFF"),
                auxAxisStroke: HoyiColorHex("#8A8A8E"),
                auxGridMajor: HoyiColorHex("#D8D8D2"),
                auxGridMinor: HoyiColorHex("#E4E4E0"),
                secondaryTickAlpha: 210.0 / 255.0,
                secondaryCaptionAlpha: 225.0 / 255.0,
                primaryTickAlpha: 240.0 / 255.0
            )
        case (false, true):
            return ChartThemeTokens(
                livePlotCanvas: HoyiColorHex("#141D1F"),
                livePlotFrame: HoyiColorHex("#2F3F41"),
                liveAxisStroke: HoyiColorHex("#5D7577"),
                liveGridMajor: HoyiColorHex("#2E3D3F"),
                liveGridMinor: HoyiColorHex("#222E30"),
                embeddedChartSurface: HoyiColorHex("#182223"),
                embeddedAxisStroke: HoyiColorHex("#A9B9B8"),
                embeddedGridMajor: HoyiColorHex("#3B4B4C"),
                embeddedGridMinor: HoyiColorHex("#283537"),
                auxSurface: HoyiColorHex("#1B2526"),
                auxAxisStroke: HoyiColorHex("#5D7577"),
                auxGridMajor: HoyiColorHex("#3B4B4C"),
                auxGridMinor: HoyiColorHex("#2D3B3C"),
                secondaryTickAlpha: 185.0 / 255.0,
                secondaryCaptionAlpha: 220.0 / 255.0,
                primaryTickAlpha: 1.0
            )
        case (false, false):
            return ChartThemeTokens(
                livePlotCanvas: HoyiColorHex("#FCFDFF"),
                livePlotFrame: HoyiColorHex("#EAEEF4"),
                liveAxisStroke: HoyiColorHex("#7F92A0"),
                liveGridMajor: HoyiColorHex("#D6DFE5"),
                liveGridMinor: HoyiColorHex("#E8EEF2"),
                embeddedChartSurface: HoyiColorHex("#FDFEFD"),
                embeddedAxisStroke: HoyiColorHex("#657183"),
                embeddedGridMajor: HoyiColorHex("#D6DFE5"),
                embeddedGridMinor: HoyiColorHex("#E8EEF2"),
                auxSurface: HoyiColorHex("#FFFFFF"),
                auxAxisStroke: HoyiColorHex("#7F92A0"),
                auxGridMajor: HoyiColorHex("#D6DFE5"),
                auxGridMinor: HoyiColorHex("#E5EBF0"),
                secondaryTickAlpha: 185.0 / 255.0,
                secondaryCaptionAlpha: 220.0 / 255.0,
                primaryTickAlpha: 1.0
            )
        }
    }

    public static func resolve(_ appearance: AppAppearance) -> ChartThemeTokens {
        resolve(studio: appearance.interfaceStyle == .studio, dark: appearance.dark)
    }

    /// Locked 6+1 live/history chart series colors (independent of the 4 brand palettes).
    public static func liveMetricColor(
        for metric: LiveChartMetric,
        studio: Bool,
        dark: Bool
    ) -> HoyiColorHex {
        if studio {
            if dark {
                switch metric {
                case .pressure: return HoyiColorHex("#5B8FF9")
                case .water: return HoyiColorHex("#9BA6BD")
                case .weight, .yield: return HoyiColorHex("#D98A56")
                case .flow: return HoyiColorHex("#8CC2A0")
                case .waterFlow: return HoyiColorHex("#4AC3D4")
                case .temperature: return HoyiColorHex("#E5B97B")
                case .leverOpening: return HoyiColorHex("#EEEEF4")
                }
            } else {
                switch metric {
                case .pressure: return HoyiColorHex("#2B62D6")
                case .water: return HoyiColorHex("#3C4A63")
                case .weight, .yield: return HoyiColorHex("#B8652F")
                case .flow: return HoyiColorHex("#2F8057")
                case .waterFlow: return HoyiColorHex("#00758F")
                case .temperature: return HoyiColorHex("#A66E1B")
                case .leverOpening: return HoyiColorHex("#1C1C21")
                }
            }
        } else {
            if dark {
                switch metric {
                case .pressure: return HoyiColorHex("#6EA8FF")
                case .water: return HoyiColorHex("#A89BFF")
                case .weight, .yield: return HoyiColorHex("#F485B1")
                case .flow: return HoyiColorHex("#4CD8A7")
                case .waterFlow: return HoyiColorHex("#33C9E8")
                case .temperature: return HoyiColorHex("#F6B655")
                case .leverOpening: return HoyiColorHex("#EEEEF4")
                }
            } else {
                switch metric {
                case .pressure: return HoyiColorHex("#1F6FD6")
                case .water: return HoyiColorHex("#6D5BD0")
                case .weight, .yield: return HoyiColorHex("#B83B6E")
                case .flow: return HoyiColorHex("#0D9468")
                case .waterFlow: return HoyiColorHex("#007796")
                case .temperature: return HoyiColorHex("#D97706")
                case .leverOpening: return HoyiColorHex("#1C1C21")
                }
            }
        }
    }

    public static func liveMetricColor(
        for metric: LiveChartMetric,
        appearance: AppAppearance
    ) -> HoyiColorHex {
        liveMetricColor(
            for: metric,
            studio: appearance.interfaceStyle == .studio,
            dark: appearance.dark
        )
    }
}

/// Series data for one metric inside a live or standalone multi-curve chart.
public struct LiveMetricChartSeries: Equatable, Sendable {
    public let metric: LiveChartMetric
    public let current: [[ChartValue]]
    public let reference: [[ChartValue]]
    public let range: ChartRange
    public let step: Double

    public init(
        metric: LiveChartMetric,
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

/// Display-only multi-curve chart dataset preserving pause baselines and non-brewing break timestamps
/// so display gap-bridging (`<= 1500 ms`) never crosses an explicit `brewing == false` pause.
public struct LiveChartData: Equatable, Sendable {
    public let series: [LiveMetricChartSeries]
    public let observedThroughMs: Int64?
    public let timeEndMs: Int64
    public let waterResetsMs: [Int64]
    public let referenceWaterResetsMs: [Int64]
    public let pauseBaselineMs: Set<Int64>
    public let timeStartMs: Int64
    public let nonBrewingBreakMs: [Int64]
    public let referenceNonBrewingBreakMs: [Int64]

    public init(
        series: [LiveMetricChartSeries],
        observedThroughMs: Int64?,
        timeEndMs: Int64,
        waterResetsMs: [Int64] = [],
        referenceWaterResetsMs: [Int64] = [],
        pauseBaselineMs: Set<Int64> = [],
        timeStartMs: Int64 = 0,
        nonBrewingBreakMs: [Int64] = [],
        referenceNonBrewingBreakMs: [Int64] = []
    ) {
        self.series = series
        self.observedThroughMs = observedThroughMs
        self.timeEndMs = timeEndMs
        self.waterResetsMs = waterResetsMs
        self.referenceWaterResetsMs = referenceWaterResetsMs
        self.pauseBaselineMs = pauseBaselineMs
        self.timeStartMs = timeStartMs
        self.nonBrewingBreakMs = nonBrewingBreakMs
        self.referenceNonBrewingBreakMs = referenceNonBrewingBreakMs
    }

    public func series(for metric: LiveChartMetric) -> LiveMetricChartSeries? {
        series.first { $0.metric == metric }
    }
}

/// Display-only fixed axis bounds mirroring upstream `FixedChartAxes.kt`.
/// Never changes observations, extraction controls, or persisted history.
public enum FixedChartAxes {
    public static let preferencesGroup = "chart_display"
    public static let fixedAxesKey = "fixed_axes"
    public static let defaultFixedAxes = false
    public static let initialTimeSecondsKey = "initial_time_seconds"
    public static let defaultInitialTimeSeconds = 40
    public static let adaptiveSmoothingKey = "adaptive_smoothing"
    public static let defaultAdaptiveSmoothing = true

    public static func initialTimeSeconds(_ stored: Int?) -> Int {
        if let stored, stored > 0 {
            return stored
        }
        return defaultInitialTimeSeconds
    }

    public static func axis(for metric: LiveChartMetric) -> ChartAxisScale.YAxis {
        switch metric {
        case .pressure:
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 15), step: 3)
        case .water:
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20)
        case .flow, .waterFlow:
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 5), step: 1)
        case .temperature:
            return ChartAxisScale.YAxis(range: ChartRange(low: 80, high: 100), step: 5)
        case .yield, .weight:
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 60), step: 10)
        case .leverOpening:
            return ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20)
        }
    }

    public struct Overflow: Equatable, Sendable {
        public let time: Bool
        public let metrics: Set<LiveChartMetric>

        public var any: Bool { time || !metrics.isEmpty }

        public init(time: Bool, metrics: Set<LiveChartMetric>) {
            self.time = time
            self.metrics = metrics
        }
    }

    public static func overflow(
        data: LiveChartData,
        visible: Set<LiveChartMetric>,
        reference: Bool = false
    ) -> Overflow {
        let activeSeries = data.series.filter { visible.contains($0.metric) }
        func values(of item: LiveMetricChartSeries) -> [ChartValue] {
            (reference ? item.reference : item.current).flatMap { $0 }
        }
        let timeOverflow: Bool
        if reference {
            timeOverflow = activeSeries.contains { item in
                values(of: item).contains { $0.elapsedMs > data.timeEndMs }
            }
        } else {
            timeOverflow = (data.observedThroughMs ?? 0) > data.timeEndMs
        }
        let metricOverflows = Set(
            activeSeries.compactMap { item -> LiveChartMetric? in
                let range = axis(for: item.metric).range
                let exceeded = values(of: item).contains { $0.value < range.low || $0.value > range.high }
                return exceeded ? item.metric : nil
            }
        )
        return Overflow(time: timeOverflow, metrics: metricOverflows)
    }
}

/// Shared right-hand flow axis & dual-flow readout slot coordinator (`WATER_FLOW` mL/s + `FLOW` g/s).
/// Collapses both flow series onto one right-hand axis column (fixed `0–5`, step `1`).
public enum SharedFlowAxis {
    public enum Mode: String, Equatable, Hashable, Sendable {
        case none
        case waterOnly
        case cupOnly
        case dual
    }

    public struct AxisColumns: Equatable, Sendable {
        public let left: [LiveChartMetric]
        public let right: [LiveChartMetric]

        public init(left: [LiveChartMetric], right: [LiveChartMetric]) {
            self.left = left
            self.right = right
        }
    }

    /// Fixed right-hand shared flow axis (`0–5`, step `1`) shared by `WATER_FLOW` and `FLOW`.
    public static let fixedAxis: ChartAxisScale.YAxis = FixedChartAxes.axis(for: .waterFlow)

    public static func mode(
        data: LiveChartData,
        unavailableMetrics: Set<LiveChartMetric> = [],
        historicalSnapshot: Bool = false
    ) -> Mode {
        let water = data.series(for: .waterFlow)
        let cup = data.series(for: .flow)
        if water == nil && cup == nil { return .none }
        if water == nil { return .cupOnly }
        if cup == nil { return .waterOnly }
        let hasCupData = !(cup?.current.isEmpty ?? true) || !(cup?.reference.isEmpty ?? true)
        let cupEffective = hasCupData || (!historicalSnapshot && !unavailableMetrics.contains(.flow))
        return cupEffective ? .dual : .waterOnly
    }

    /// Cycles focus on the dual-flow readout slot: `.waterFlow` -> `.flow` -> `nil`.
    public static func nextDualFocus(_ currentSelected: LiveChartMetric?) -> LiveChartMetric? {
        switch currentSelected {
        case .waterFlow:
            return .flow
        case .flow:
            return nil
        default:
            return .waterFlow
        }
    }

    /// Maps `.waterFlow` onto the shared flow readout slot (keyed by `.flow` in live tile maps).
    public static func rangeSlotMetric(_ metric: LiveChartMetric) -> LiveChartMetric {
        metric == .waterFlow ? .flow : metric
    }

    /// Suppresses gradient area fills under both flow curves when dual-flow is shown without focus.
    public static func shouldSuppressDualFlowAreaFill(
        mode: Mode,
        focusedMetric: LiveChartMetric?
    ) -> Bool {
        mode == .dual && focusedMetric != .waterFlow && focusedMetric != .flow
    }

    /// Formats the shared flow axis range label for accessibility and axis headers.
    public static func formatFlowRange(
        data: LiveChartData,
        mode: Mode,
        metric: LiveChartMetric,
        missingText: String,
        formatNumber: (Double) -> String
    ) -> String {
        let water = data.series(for: .waterFlow)
        let cup = data.series(for: .flow)
        switch mode {
        case .dual:
            guard let range = (water ?? cup)?.range else { return missingText }
            return "\(formatNumber(range.low))–\(formatNumber(range.high)) mL/s · g/s"
        case .waterOnly:
            guard let range = (water ?? cup)?.range else { return missingText }
            return "\(formatNumber(range.low))–\(formatNumber(range.high)) \(LiveChartMetric.waterFlow.unit)"
        case .cupOnly, .none:
            let active = metric == .waterFlow ? (water ?? cup) : cup
            let unit = metric == .waterFlow ? LiveChartMetric.waterFlow.unit : LiveChartMetric.flow.unit
            guard let range = active?.range else { return missingText }
            return "\(formatNumber(range.low))–\(formatNumber(range.high)) \(unit)"
        }
    }

    /// Filters live/standalone series down to the user's currently visible curves.
    public static func filterVisible(
        data: LiveChartData,
        visibleMetrics: Set<LiveChartMetric>,
        liveChart: Bool
    ) -> LiveChartData {
        guard liveChart else { return data }
        return LiveChartData(
            series: data.series.filter { visibleMetrics.contains($0.metric) },
            observedThroughMs: data.observedThroughMs,
            timeEndMs: data.timeEndMs,
            waterResetsMs: data.waterResetsMs,
            referenceWaterResetsMs: data.referenceWaterResetsMs,
            pauseBaselineMs: data.pauseBaselineMs,
            timeStartMs: data.timeStartMs,
            nonBrewingBreakMs: data.nonBrewingBreakMs,
            referenceNonBrewingBreakMs: data.referenceNonBrewingBreakMs
        )
    }

    /// Planned left/right axis columns from visible series, collapsing dual flow into one right column
    /// and strictly excluding `.leverOpening`.
    public static func axisColumns(
        data: LiveChartData,
        unavailableMetrics: Set<LiveChartMetric> = [],
        historicalSnapshot: Bool = false
    ) -> AxisColumns {
        let left: [LiveChartMetric] = [.temperature, .pressure].filter { metric in
            data.series.contains { $0.metric == metric }
        }
        let flowMode = mode(
            data: data,
            unavailableMetrics: unavailableMetrics,
            historicalSnapshot: historicalSnapshot
        )
        let flowRepresentative: LiveChartMetric?
        switch flowMode {
        case .waterOnly, .dual:
            flowRepresentative = .waterFlow
        case .cupOnly:
            flowRepresentative = .flow
        case .none:
            flowRepresentative = nil
        }
        var right: [LiveChartMetric] = []
        if let flowRepresentative {
            right.append(flowRepresentative)
        }
        for metric in [LiveChartMetric.yield, LiveChartMetric.water] where data.series.contains(where: { $0.metric == metric }) {
            right.append(metric)
        }
        return AxisColumns(left: left, right: right)
    }
}

/// Shared column geometry for the dual-flow readout slot so decimal points stay vertically aligned.
public enum DualFlowColumnLayout {
    public static let units: [String] = [LiveChartMetric.waterFlow.unit, LiveChartMetric.flow.unit]

    public static func lockedUnitColumnWidth(measureText: (String) -> Double) -> Int {
        let maxWidth = units
            .map { Int(ceil(measureText($0))) }
            .max() ?? 0
        return max(maxWidth, 0)
    }

    public static func numberRightEdge(
        rowContentWidth: Int,
        unitGap: Int,
        lockedUnitWidth: Int
    ) -> Int {
        max(rowContentWidth - lockedUnitWidth - unitGap, 0)
    }
}

/// Display-only chart series selection preferences (`chart_series`). Never passed to device control or storage.
public enum ChartSeriesSelection {
    public static let preferencesGroup = "chart_series"
    public static let visibleKey = "visible"
    public static let leverVisibleKey = "lever_opening_visible"
    public static let leverDefaultVisible = true
    public static let selectableMetrics: [LiveChartMetric] = LiveChartMetric.selectableLiveMetrics
    public static let defaults: Set<LiveChartMetric> = Set(LiveChartMetric.defaultLiveMetrics)

    public static func decode(_ names: Set<String>?) -> Set<LiveChartMetric> {
        guard let names else { return defaults }
        let matched = Set(
            names.compactMap { name in
                selectableMetrics.first { $0.rawValue == name }
            }
        )
        return matched.isEmpty ? defaults : matched
    }

    public static func encode(_ metrics: Set<LiveChartMetric>) -> Set<String> {
        let filtered = metrics.intersection(selectableMetrics)
        let target = filtered.isEmpty ? defaults : filtered
        return Set(target.map(\.rawValue))
    }

    /// Toggles a standard curve while enforcing at least 1 visible curve.
    public static func toggle(
        _ current: Set<LiveChartMetric>,
        metric: LiveChartMetric
    ) -> Set<LiveChartMetric> {
        guard selectableMetrics.contains(metric) else { return current }
        if !current.contains(metric) {
            return current.union([metric])
        }
        let next = current.subtracting([metric])
        return next.isEmpty ? current : next
    }

    /// Combines the 6 standard selections with the dynamic `.leverOpening` overlay toggle.
    public static func effectiveVisible(
        selected: Set<LiveChartMetric>,
        leverAvailable: Bool,
        leverVisible: Bool
    ) -> Set<LiveChartMetric> {
        var result = selected.intersection(selectableMetrics)
        if result.isEmpty {
            result = defaults
        }
        if leverAvailable && leverVisible {
            result.insert(.leverOpening)
        }
        return result
    }

    /// Returns `(visibleCount, totalCount)` for `曲线 N/6` (or `N/7` when left-lever data is available).
    public static func selectorFraction(
        selected: Set<LiveChartMetric>,
        leverAvailable: Bool,
        leverVisible: Bool
    ) -> (visible: Int, total: Int) {
        let baseVisible = selected.intersection(selectableMetrics).count
        let normalizedVisible = baseVisible > 0 ? baseVisible : defaults.count
        if leverAvailable {
            return (normalizedVisible + (leverVisible ? 1 : 0), selectableMetrics.count + 1)
        }
        return (normalizedVisible, selectableMetrics.count)
    }

    /// Strips hidden metrics and always excludes `.leverOpening` from physical axis animation maps.
    public static func filterAxisKeys<Value>(
        _ values: [LiveChartMetric: Value],
        visible: Set<LiveChartMetric>
    ) -> [LiveChartMetric: Value] {
        values.filter { key, _ in
            visible.contains(key) && key.ownsPhysicalYAxis
        }
    }
}

/// Display-only raw 1.0s rolling weight derivative mirroring upstream `CupFlowProjection.kt`.
/// Used when adaptive curve smoothing is turned OFF (`RawChartDisplaySmoother`) and as the baseline
/// reference for smoothing tests. Never replaces raw scale samples or controller logic.
public enum CupFlowProjection {
    public static let minValidWeightHundredths = -500
    private static let resetDropHundredths = 100
    private static let tarePreviousMinHundredths = 80
    private static let tareZeroMaxHundredths = 50

    internal static func isWeightReset(previousWeight: Int, currentWeight: Int) -> Bool {
        previousWeight - currentWeight >= resetDropHundredths ||
            (previousWeight > tarePreviousMinHundredths && currentWeight <= tareZeroMaxHundredths)
    }

    public static func values(_ points: [ShotPoint]) -> [Double?] {
        var window: [ShotPoint] = []
        window.reserveCapacity(16)
        var previous: ShotPoint?

        return points.map { point in
            let weight = point.weightHundredthsGram
            let last = previous
            previous = point

            guard point.brewing != false,
                  let weight,
                  weight >= minValidWeightHundredths
            else {
                window.removeAll(keepingCapacity: true)
                return nil
            }

            if last == nil
                || last?.weightHundredthsGram == nil
                || (last?.weightHundredthsGram ?? .min) < minValidWeightHundredths
                || point.elapsedMs <= (last?.elapsedMs ?? .min)
                || point.elapsedMs - (last?.elapsedMs ?? 0) > 1_500
                || isWeightReset(previousWeight: last!.weightHundredthsGram!, currentWeight: weight)
            {
                window.removeAll(keepingCapacity: true)
            }

            while let first = window.first, point.elapsedMs - first.elapsedMs > 1_500 {
                window.removeFirst()
            }

            var base: ShotPoint?
            var bestDistance = Int64.max
            for candidate in window {
                let dt = point.elapsedMs - candidate.elapsedMs
                if dt >= 250 {
                    let distance = abs(dt - 1_000)
                    if distance < bestDistance {
                        bestDistance = distance
                        base = candidate
                    }
                }
            }

            if let base, let baseWeight = base.weightHundredthsGram,
               isWeightReset(previousWeight: baseWeight, currentWeight: weight)
            {
                window.removeAll(keepingCapacity: true)
                window.append(point)
                return nil
            }

            window.append(point)
            guard let base, let baseWeight = base.weightHundredthsGram else {
                return nil
            }
            let duration = point.elapsedMs - base.elapsedMs
            guard duration >= 250, duration <= 1_500 else {
                return nil
            }
            return max(0.0, Double(Int64(weight) - Int64(baseWeight)) * 10.0 / Double(duration))
        }
    }
}

/// Multi-curve display-only projection mirroring upstream `FourMetricChartProjection.kt`
/// with pluggable `ChartDisplaySmoothingPolicy` (default `OneEuroChartDisplaySmoother`).
public enum LiveChartProjection {
    public static let maxGapMs: Int64 = 1_500
    public static let liveExpansionThreshold: Double = 0.85
    public static let liveExpansionHeadroom: Double = 1.4
    public static let liveExpansionFactor: Double = 1.6
    public static let liveMaxObservedFraction: Double = 0.92

    public enum ProjectionError: Error, Equatable, Sendable {
        case invalidTimeline
        case invalidExpectedRange(LiveChartMetric)
        case invalidPreviousRange(LiveChartMetric)
    }

    /// Machine physical flowmeter reading (`mL/s`): blank during explicit `brewing == false`,
    /// clamped non-negative otherwise.
    public static func rawWaterFlowMlPerSecond(for point: ShotPoint) -> Double? {
        guard point.brewing != false else { return nil }
        return max(0.0, Double(point.machineFlowTenthsMlPerSecond) / 10.0)
    }

    /// Confirmed closed-valve phase baseline timestamps (`brewing == false`, `valveOpen == false`, `brewWait == false`).
    public static func pauseBaselines(in samples: [ShotPoint]) -> Set<Int64> {
        var result = Set<Int64>()
        var activeCup = false
        var previous: ShotPoint?
        for point in samples {
            let adjacent: Bool
            if let previous {
                let dt = point.elapsedMs - previous.elapsedMs
                adjacent = dt >= 1 && dt <= maxGapMs
            } else {
                adjacent = false
            }
            if !adjacent {
                activeCup = false
            }
            if let bits = point.statusBits,
               activeCup,
               adjacent,
               (bits & 0x40) == 0,
               (bits & 0x20) == 0,
               point.brewing == false
            {
                result.insert(point.elapsedMs)
            }
            if point.brewing == true {
                activeCup = true
            } else if !result.contains(point.elapsedMs) {
                activeCup = false
            }
            previous = point
        }
        return result
    }

    /// Observed non-brewing / pause timestamps (`brewing == false`) so display gap-bridging never crosses a real pause.
    public static func nonBrewingBreaks(in samples: [ShotPoint]) -> [Int64] {
        samples.compactMap { $0.brewing == false ? $0.elapsedMs : nil }
    }

    public static func build(
        points: [ShotPoint],
        reference: [ShotPoint] = [],
        previousRanges: [LiveChartMetric: ChartRange] = [:],
        livePauseBaseline: Bool = false,
        liveFlow: Bool = false,
        allowLiveExpansion: Bool = true,
        expectedLiveRanges: [LiveChartMetric: ChartRange] = [:],
        previousSteps: [LiveChartMetric: Double] = [:],
        expandAllLiveAxes: Bool = false,
        includeLiveWeight: Bool = false,
        fixedLiveAxes: Bool = false,
        fixedInitialTimeSeconds: Int = FixedChartAxes.defaultInitialTimeSeconds,
        includeWaterFlow: Bool = false,
        visibleLiveMetrics: Set<LiveChartMetric>? = nil,
        includeLeverOpening: Bool = false,
        leverOpeningProvider: (@Sendable (ShotPoint) -> Double?)? = nil,
        smoothingPolicy: any ChartDisplaySmoothingPolicy = OneEuroChartDisplaySmoother()
    ) throws -> LiveChartData {
        try validate(points)
        try validate(reference)
        for (metric, range) in expectedLiveRanges {
            guard range.low.isFinite, range.high.isFinite, range.low < range.high else {
                throw ProjectionError.invalidExpectedRange(metric)
            }
        }
        for (metric, range) in previousRanges {
            guard range.low.isFinite, range.high.isFinite, range.low < range.high else {
                throw ProjectionError.invalidPreviousRange(metric)
            }
        }

        let referenceDrivesLiveAxes = liveFlow && points.isEmpty
        let hasLeverOpeningData: Bool
        if let leverOpeningProvider {
            hasLeverOpeningData = points.contains { leverOpeningProvider($0) != nil }
                || reference.contains { leverOpeningProvider($0) != nil }
        } else {
            hasLeverOpeningData = false
        }

        var rawMetrics: [LiveChartMetric]
        if liveFlow {
            rawMetrics = includeLiveWeight ? LiveChartMetric.selectableLiveMetrics : LiveChartMetric.defaultLiveMetrics
            if includeLeverOpening {
                rawMetrics.append(.leverOpening)
            }
        } else {
            rawMetrics = LiveChartMetric.historicalMetrics
            if includeWaterFlow {
                rawMetrics.append(.waterFlow)
            }
            if points.contains(where: { $0.beverageHundredthsGram != nil })
                || reference.contains(where: { $0.beverageHundredthsGram != nil })
            {
                rawMetrics.append(.yield)
            }
            if hasLeverOpeningData {
                rawMetrics.append(.leverOpening)
            }
        }

        var segmented: [(metric: LiveChartMetric, current: [[ChartValue]], historic: [[ChartValue]])] = []
        segmented.reserveCapacity(rawMetrics.count)
        for metric in rawMetrics {
            let current = segments(
                samples: points,
                metric: metric,
                livePauseBaseline: livePauseBaseline,
                liveFlow: liveFlow,
                leverOpeningProvider: leverOpeningProvider,
                smoothingPolicy: smoothingPolicy
            )
            let historic = segments(
                samples: reference,
                metric: metric,
                livePauseBaseline: false,
                liveFlow: false,
                leverOpeningProvider: leverOpeningProvider,
                smoothingPolicy: smoothingPolicy
            )
            if (metric == .weight || metric == .yield || metric == .leverOpening)
                && current.isEmpty && historic.isEmpty
            {
                continue
            }
            segmented.append((metric, current, historic))
        }

        let shareFlowAxis = liveFlow && !fixedLiveAxes
            && visibleLiveMetrics?.contains(.waterFlow) == true
            && visibleLiveMetrics?.contains(.flow) == true

        let sharedFlowAxis: ChartAxisScale.YAxis?
        if shareFlowAxis {
            let flowEntries = segmented.filter { $0.metric == .waterFlow || $0.metric == .flow }
            let combinedValues = flowEntries.flatMap { entry in
                (referenceDrivesLiveAxes ? entry.current + entry.historic : entry.current)
                    .flatMap { $0 }
                    .map(\.value)
            }
            let oldRanges = [previousRanges[.waterFlow], previousRanges[.flow]].compactMap { $0 }
            let combinedOld: ChartRange? = oldRanges.isEmpty ? nil : ChartRange(
                low: oldRanges.map(\.low).min()!,
                high: oldRanges.map(\.high).max()!
            )
            let expectedList = [expectedLiveRanges[.waterFlow], expectedLiveRanges[.flow]].compactMap { $0 }
            let combinedExpected: ChartRange? = expectedList.isEmpty ? nil : ChartRange(
                low: expectedList.map(\.low).min()!,
                high: expectedList.map(\.high).max()!
            )
            let prevStep = previousSteps[.waterFlow] ?? previousSteps[.flow]
            let anyCurrent = flowEntries.contains { !$0.current.isEmpty }
            sharedFlowAxis = resolveAxis(
                metric: .waterFlow,
                values: combinedValues,
                old: combinedOld,
                live: true,
                allowLiveExpansion: allowLiveExpansion,
                expected: combinedExpected,
                previousStep: prevStep,
                expandAll: expandAllLiveAxes && anyCurrent
            )
        } else {
            sharedFlowAxis = nil
        }

        let builtSeries: [LiveMetricChartSeries] = segmented.map { entry in
            let axisValues = (!liveFlow || referenceDrivesLiveAxes)
                ? (entry.current + entry.historic)
                : entry.current
            let values = axisValues.flatMap { $0 }.map(\.value)
            let axis: ChartAxisScale.YAxis
            if entry.metric == .leverOpening {
                axis = ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20)
            } else if liveFlow && fixedLiveAxes {
                axis = FixedChartAxes.axis(for: entry.metric)
            } else if let sharedFlowAxis, entry.metric == .waterFlow || entry.metric == .flow {
                axis = sharedFlowAxis
            } else {
                axis = resolveAxis(
                    metric: entry.metric,
                    values: values,
                    old: previousRanges[entry.metric],
                    live: liveFlow,
                    allowLiveExpansion: allowLiveExpansion,
                    expected: expectedLiveRanges[entry.metric],
                    previousStep: previousSteps[entry.metric],
                    expandAll: expandAllLiveAxes && !entry.current.isEmpty
                )
            }
            return LiveMetricChartSeries(
                metric: entry.metric,
                current: entry.current,
                reference: entry.historic,
                range: axis.range,
                step: axis.step
            )
        }

        let referenceEnd: Int64 = (!liveFlow || referenceDrivesLiveAxes) ? (reference.last?.elapsedMs ?? 0) : 0
        let observedThrough = points.last?.elapsedMs
        let timeEnd: Int64
        if liveFlow && fixedLiveAxes {
            let initialMs = Int64(FixedChartAxes.initialTimeSeconds(fixedInitialTimeSeconds)) * 1_000
            timeEnd = max(initialMs, observedThrough ?? 0)
        } else if liveFlow {
            timeEnd = max(10_000, observedThrough ?? referenceEnd)
        } else {
            timeEnd = ChartAxisScale.timeAxis(
                timeEndMs: max(1_000, max(observedThrough ?? 0, referenceEnd)),
                roundUp: true
            ).endMs
        }

        return LiveChartData(
            series: builtSeries,
            observedThroughMs: observedThrough,
            timeEndMs: timeEnd,
            waterResetsMs: waterResets(in: points),
            referenceWaterResetsMs: waterResets(in: reference),
            pauseBaselineMs: livePauseBaseline ? pauseBaselines(in: points) : [],
            timeStartMs: 0,
            nonBrewingBreakMs: nonBrewingBreaks(in: points),
            referenceNonBrewingBreakMs: nonBrewingBreaks(in: reference)
        )
    }

    // MARK: - Private Helpers

    private static func validate(_ samples: [ShotPoint]) throws {
        guard samples.allSatisfy({ $0.elapsedMs >= 0 }) else {
            throw ProjectionError.invalidTimeline
        }
        for idx in samples.indices.dropFirst() where samples[idx].elapsedMs <= samples[idx - 1].elapsedMs {
            throw ProjectionError.invalidTimeline
        }
    }

    private static func waterResets(in samples: [ShotPoint]) -> [Int64] {
        var resets: [Int64] = []
        for idx in samples.indices.dropFirst() where samples[idx].waterTenthsMl < samples[idx - 1].waterTenthsMl {
            resets.append(samples[idx].elapsedMs)
        }
        return resets
    }

    private static func rawValue(
        point: ShotPoint,
        metric: LiveChartMetric,
        leverOpeningProvider: (@Sendable (ShotPoint) -> Double?)?
    ) -> Double? {
        switch metric {
        case .pressure:
            return point.chartPressureBar
        case .water:
            return Double(point.waterTenthsMl) / 10.0
        case .weight:
            return point.weightHundredthsGram.map { Double($0) / 100.0 }
        case .yield:
            return point.beverageHundredthsGram.map { Double($0) / 100.0 }
        case .flow:
            return nil
        case .waterFlow:
            return rawWaterFlowMlPerSecond(for: point)
        case .temperature:
            return point.displayTemperatureC
        case .leverOpening:
            guard point.brewing != false, let value = leverOpeningProvider?(point), value.isFinite else {
                return nil
            }
            return (0.0...100.0).contains(value) ? value : nil
        }
    }

    private static func segments(
        samples: [ShotPoint],
        metric: LiveChartMetric,
        livePauseBaseline: Bool,
        liveFlow: Bool,
        leverOpeningProvider: (@Sendable (ShotPoint) -> Double?)?,
        smoothingPolicy: any ChartDisplaySmoothingPolicy
    ) -> [[ChartValue]] {
        let cupFlowValues = metric == .flow ? smoothingPolicy.liveCupFlow(samples) : []
        let waterFlowValues = (metric == .waterFlow && liveFlow) ? smoothingPolicy.liveWaterFlow(samples) : []
        let pauses = (livePauseBaseline && metric == .pressure) ? pauseBaselines(in: samples) : []

        var result: [[ChartValue]] = []
        var active: [ChartValue] = []
        var previous: ShotPoint?

        for (index, point) in samples.enumerated() {
            let actual: Double?
            if metric == .flow {
                actual = cupFlowValues[index]
            } else if metric == .waterFlow && liveFlow {
                actual = waterFlowValues[index]
            } else if pauses.contains(point.elapsedMs) {
                actual = 0.0
            } else {
                actual = rawValue(point: point, metric: metric, leverOpeningProvider: leverOpeningProvider)
            }

            guard let actual else {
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

    private static func resolveAxis(
        metric: LiveChartMetric,
        values: [Double],
        old: ChartRange?,
        live: Bool,
        allowLiveExpansion: Bool,
        expected: ChartRange?,
        previousStep: Double?,
        expandAll: Bool
    ) -> ChartAxisScale.YAxis {
        if live {
            let observedMax = values.max()
            let observedMin = values.min()
            guard let old else {
                let insideInitial = observedMax == nil ||
                    (observedMax! <= metric.initialHigh && observedMin! >= metric.initialLow)
                if insideInitial && !(expandAll && expected != nil) {
                    return ChartAxisScale.yAxis(low: metric.initialLow, high: metric.initialHigh, targetDivisions: 5)
                }
                return expandLive(
                    metric: metric,
                    low: metric.initialLow,
                    high: metric.initialHigh,
                    observedMin: observedMin,
                    observedMax: observedMax,
                    highTriggered: (observedMax ?? metric.initialHigh) > metric.initialHigh || (expandAll && expected != nil),
                    lowTriggered: (observedMin ?? metric.initialLow) < metric.initialLow || (expandAll && expected != nil && !metric.anchorZero),
                    targetDivisions: 4,
                    expected: expected
                )
            }
            let span = old.high - old.low
            let highReached = observedMax.map { $0 >= old.low + span * liveExpansionThreshold } ?? false
            let lowReached = !metric.anchorZero && (observedMin.map { $0 <= old.low + span * (1.0 - liveExpansionThreshold) } ?? false)
            let highClipped = observedMax.map { $0 > old.high } ?? false
            let lowClipped = observedMin.map { $0 < old.low } ?? false
            let mustExpand = highClipped || lowClipped
            if !mustExpand && !(allowLiveExpansion && (highReached || lowReached)) {
                let step = previousStep ?? stepForRange(old)
                if !(expandAll && expected != nil) {
                    return ChartAxisScale.YAxis(range: old, step: step)
                }
            }
            return expandLive(
                metric: metric,
                low: old.low,
                high: old.high,
                observedMin: observedMin,
                observedMax: observedMax,
                highTriggered: highClipped || (allowLiveExpansion && highReached) || (expandAll && expected != nil),
                lowTriggered: lowClipped || (allowLiveExpansion && lowReached) || (expandAll && expected != nil && !metric.anchorZero),
                targetDivisions: 4,
                expected: expected
            )
        }

        var low: Double
        var high: Double
        if values.isEmpty {
            low = min(metric.emptyLow, old?.low ?? metric.emptyLow)
            high = max(metric.emptyHigh, old?.high ?? metric.emptyHigh)
        } else {
            low = values.min() ?? metric.emptyLow
            high = values.max() ?? metric.emptyHigh
            if metric.anchorZero {
                low = min(low, 0.0)
                high = max(high, 0.0)
            }
            if high - low < metric.minSpan {
                if metric.anchorZero {
                    high = low + metric.minSpan
                } else {
                    let center = (low + high) * 0.5
                    low = center - metric.minSpan * 0.5
                    high = center + metric.minSpan * 0.5
                }
            }
            if let old {
                low = min(low, old.low)
                high = max(high, old.high)
            }
        }
        return ChartAxisScale.yAxis(low: low, high: high, targetDivisions: 5)
    }

    private static func expandLive(
        metric: LiveChartMetric,
        low: Double,
        high: Double,
        observedMin: Double?,
        observedMax: Double?,
        highTriggered: Bool,
        lowTriggered: Bool,
        targetDivisions: Int,
        expected: ChartRange?
    ) -> ChartAxisScale.YAxis {
        let marginSpan = max(high - low, metric.minSpan)
        var newLow = low
        var newHigh = high

        if let expected, metric == .temperature {
            var targetHigh = expected.high
            var targetLow = expected.low
            if targetHigh - targetLow < metric.minSpan {
                targetLow = targetHigh - metric.minSpan
            }
            if let observedMax, observedMax > targetHigh {
                targetHigh = ceil(observedMax)
            }
            if let observedMin, observedMin < targetLow {
                targetLow = floor(observedMin)
            }
            return ChartAxisScale.yAxis(low: min(low, targetLow), high: max(high, targetHigh), targetDivisions: 5)
        } else if let expected {
            var targetLow = expected.low
            var rawHigh = expected.high
            if let observedMax, observedMax > rawHigh {
                rawHigh = max(observedMax * 1.2, rawHigh * 1.2)
            }
            if let observedMin, observedMin < targetLow {
                targetLow = -max(-observedMin * 1.2, -targetLow * 1.2)
            }
            rawHigh = max(max(rawHigh, high), observedMax ?? rawHigh)
            let boundary = niceBoundary(rawHigh: rawHigh)
            let adoptedHigh = boundary?.high ?? rawHigh
            newLow = min(low, targetLow)
            let range = ChartRange(low: newLow, high: adoptedHigh)
            let candidateStep: Double
            if low == 0.0, newLow == 0.0, let boundary {
                candidateStep = boundary.step
            } else {
                candidateStep = stepForNiceRange(range)
            }
            return ChartAxisScale.YAxis(range: range, step: candidateStep > 0 ? candidateStep : stepForNiceRange(range))
        } else if metric.anchorZero {
            if highTriggered, let observedMax {
                newHigh = max(
                    observedMax * liveExpansionHeadroom,
                    high > 0.0 ? high * liveExpansionFactor : observedMax * liveExpansionHeadroom
                )
            }
            if lowTriggered, let observedMin {
                newLow = min(
                    observedMin * liveExpansionHeadroom,
                    low < 0.0 ? low * liveExpansionFactor : observedMin * liveExpansionHeadroom
                )
            }
        } else {
            if highTriggered, let observedMax {
                newHigh = max(observedMax + marginSpan * 0.4, high + marginSpan * 0.6)
            }
            if lowTriggered, let observedMin {
                newLow = min(observedMin - marginSpan * 0.4, low - marginSpan * 0.6)
            }
        }

        if let observedMax { newHigh = max(newHigh, observedMax) }
        if let observedMin { newLow = min(newLow, observedMin) }
        if let peak = observedMax, metric.anchorZero, newHigh > 0.0, peak / newHigh > liveMaxObservedFraction {
            newHigh = peak / liveMaxObservedFraction
        }
        return ChartAxisScale.yAxis(low: newLow, high: newHigh, targetDivisions: targetDivisions)
    }

    private struct NiceBoundary {
        let high: Double
        let step: Double
    }

    private static let niceMantissas: [Double] = [1, 2, 2.5, 5, 10]

    private static func niceBoundary(rawHigh: Double, minDivisions: Int = 2, maxDivisions: Int = 6) -> NiceBoundary? {
        guard rawHigh.isFinite, rawHigh > 0 else { return nil }
        let magnitude = Int(floor(log10(rawHigh)))
        var best: NiceBoundary?
        for exponent in (magnitude - 4)...(magnitude + 1) {
            let scale = pow(10.0, Double(exponent))
            for mantissa in niceMantissas {
                let step = mantissa * scale
                guard step.isFinite, step > 0 else { continue }
                for divisions in stride(from: maxDivisions, through: minDivisions, by: -1) {
                    let high = step * Double(divisions)
                    if high + 1e-4 < rawHigh { continue }
                    if let current = best {
                        if high < current.high - 1e-4 || (abs(high - current.high) <= 1e-4 && step < current.step) {
                            best = NiceBoundary(high: high, step: step)
                        }
                    } else {
                        best = NiceBoundary(high: high, step: step)
                    }
                }
            }
        }
        return best
    }

    private static func isNiceStep(_ value: Double) -> Bool {
        guard value.isFinite, value > 0 else { return false }
        let exponent = Int(floor(log10(value)))
        let scale = pow(10.0, Double(exponent))
        let mantissa = value / scale
        return niceMantissas.contains { abs($0 - mantissa) <= 1e-3 * $0 }
    }

    private static func stepForNiceRange(_ range: ChartRange, maxDivisions: Int = 6) -> Double {
        let span = range.high - range.low
        for divisions in stride(from: maxDivisions, through: 2, by: -1) {
            let candidate = span / Double(divisions)
            if isNiceStep(candidate) {
                return candidate
            }
        }
        return stepForRange(range, targetDivisions: max(maxDivisions, 2))
    }

    private static func stepForRange(_ range: ChartRange, targetDivisions: Int = 5) -> Double {
        let span = max(range.high - range.low, 1e-6)
        let step = ChartAxisScale.niceStep(span / Double(max(targetDivisions, 2)))
        let divisions = max(Int((span / step).rounded()), 2)
        return span / Double(divisions)
    }
}
