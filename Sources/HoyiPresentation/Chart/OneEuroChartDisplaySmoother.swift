import Foundation
import HoyiData

/// Pure display-layer curve smoothing strategy (Settings-toggleable, default ON).
///
/// Strictly display-only: NEVER mutates persisted `ShotPoint` storage, raw TSV/CSV exports,
/// 12-column AI/MCP projections, raw non-flow numeric readouts, `ExtractionController` stop logic,
/// or `RealExtractionClassifier` bean deduction.
public protocol ChartDisplaySmoothingPolicy: Sendable {
    var isEnabled: Bool { get }

    /// Real-time cup flow (`FLOW`, g/s) from observed `ShotPoint` scale weights.
    func liveCupFlow(_ points: [ShotPoint]) -> [Double?]

    /// Real-time machine water flow (`WATER_FLOW`, mL/s) from observed `ShotPoint` flowmeter values.
    func liveWaterFlow(_ points: [ShotPoint]) -> [Double?]

    /// Ultra-light render-only live pressure smoothing (never alters raw numeric pressure readouts or Y axis ranges).
    func livePressureSegment(
        _ segment: [ChartValue],
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue]

    /// Prepares a live growing segment for monotone cubic rendering (render-only 1€ + causal knot thinning).
    func prepareLiveRenderSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue]

    /// Display-only bridging for brief transient dropouts (`<= maxGapMs`, default 1500 ms) inside continuous brewing.
    /// Never bridges across `nonBrewingBreakMs` (`brewing == false`) or gaps `> maxGapMs`.
    func bridgeShortDisplayGaps(
        _ segments: [[ChartValue]],
        nonBrewingBreakMs: [Int64],
        maxGapMs: Int64
    ) -> [[ChartValue]]

    /// Static review pipeline for history, dual-shot comparison, and share posters:
    /// conditional 3-point Hampel + 0.0 ms reflected zero-phase Gaussian + extrema-preserving RDP.
    /// `.leverOpening` always passes through unmodified.
    func smoothStaticSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        decimate: Bool
    ) -> [ChartValue]
}

public extension ChartDisplaySmoothingPolicy {
    func livePressureSegment(_ segment: [ChartValue]) -> [ChartValue] {
        livePressureSegment(segment, pauseBaselineMs: [])
    }

    func prepareLiveRenderSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric
    ) -> [ChartValue] {
        prepareLiveRenderSegment(segment, metric: metric, pauseBaselineMs: [])
    }

    func bridgeShortDisplayGaps(
        _ segments: [[ChartValue]],
        nonBrewingBreakMs: [Int64] = []
    ) -> [[ChartValue]] {
        bridgeShortDisplayGaps(
            segments,
            nonBrewingBreakMs: nonBrewingBreakMs,
            maxGapMs: OneEuroChartDisplaySmoother.displayGapBridgeMaxMs
        )
    }

    func smoothStaticSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric
    ) -> [ChartValue] {
        smoothStaticSegment(segment, metric: metric, decimate: true)
    }
}

/// Convenience factory resolving the active display smoothing policy from the user's setting.
public enum ChartDisplaySmoother {
    public static func policy(adaptiveSmoothingEnabled: Bool) -> any ChartDisplaySmoothingPolicy {
        adaptiveSmoothingEnabled ? OneEuroChartDisplaySmoother() : RawChartDisplaySmoother()
    }
}

/// Direct raw passthrough policy when Settings → Chart Display → Adaptive curve smoothing is OFF.
/// Retains the original 1.0 s `CupFlowProjection` derivative and unsmoothed segments with zero gap bridging.
public struct RawChartDisplaySmoother: ChartDisplaySmoothingPolicy, Equatable, Sendable {
    public let isEnabled: Bool = false

    public init() {}

    public func liveCupFlow(_ points: [ShotPoint]) -> [Double?] {
        CupFlowProjection.values(points)
    }

    public func liveWaterFlow(_ points: [ShotPoint]) -> [Double?] {
        points.map(LiveChartProjection.rawWaterFlowMlPerSecond(for:))
    }

    public func livePressureSegment(
        _ segment: [ChartValue],
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue] {
        _ = pauseBaselineMs
        return segment
    }

    public func prepareLiveRenderSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue] {
        _ = metric
        _ = pauseBaselineMs
        return segment
    }

    public func bridgeShortDisplayGaps(
        _ segments: [[ChartValue]],
        nonBrewingBreakMs: [Int64],
        maxGapMs: Int64
    ) -> [[ChartValue]] {
        _ = nonBrewingBreakMs
        _ = maxGapMs
        return segments
    }

    public func smoothStaticSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        decimate: Bool
    ) -> [ChartValue] {
        _ = metric
        _ = decimate
        return segment
    }
}

/// 1:1 Swift port of upstream PR `#378` (`CurveDisplaySmoother.kt`, `03f47f91`):
/// 1) `liveCupFlow`: pre-filter causal weight-spike interception -> short-window (`0.75 s`) recency-weighted
///    linear regression -> 1€ Filter (`0.20 Hz` / `beta 0.90` / `dCutoff 0.50 Hz`), 100% prefix-invariant.
/// 2) `liveWaterFlow`: 5 Hz asymmetric single-frame impulse/Hall-dropout guard -> 1€ Filter
///    (`0.35 Hz` / `beta 0.90` / `dCutoff 0.70 Hz`) -> confirmed 2-frame zero snap, 100% prefix-invariant.
/// 3) `livePressureSegment` & `prepareLiveRenderSegment`: render-only ultra-light 1€ Filter (`0.80 Hz` / `1.00` / `1.00 Hz`)
///    + causal knot thinning preserving live tip, sharp corners, and `pauseBaselineMs` phase edges.
/// 4) `bridgeShortDisplayGaps`: continuous-brewing `<= 1500 ms` transient dropout bridging (`1501 ms` and any
///    `brewing == false` pause stay strictly disconnected).
/// 5) `smoothStaticSegment`: conditional 3-point Hampel + 0.0 ms reflected zero-phase Gaussian + extrema-preserving RDP.
public struct OneEuroChartDisplaySmoother: ChartDisplaySmoothingPolicy, Equatable, Sendable {
    public let isEnabled: Bool = true

    // --- Real-time cup flow (FLOW): short-window RWLS + 1€ Filter ---
    public static let liveFlowWindowMs: Int64 = 750
    public static let liveFlowWindowSlackMs: Int64 = 50
    public static let liveFlowMinSpanMs: Int64 = 250
    public static let liveFlowMaxGapMs: Int64 = 1_500
    public static let liveFlowRecencyDecay: Double = 0.65
    public static let liveFlowWeightSpikeBaseG: Double = 0.22
    public static let liveFlowWeightSpikeSlopeGPerS: Double = 0.75
    public static let liveFlowWeightSpikeMinTolG: Double = 0.35
    public static let liveFlowSpikeClampRatio: Double = 0.20
    public static let liveFlowOneEuroMinCutoffHz: Double = 0.20
    public static let liveFlowOneEuroBeta: Double = 0.90
    public static let liveFlowOneEuroDCutoffHz: Double = 0.50

    // --- Real-time machine water flow (WATER_FLOW): spike guard + 1€ Filter ---
    public static let liveWaterMaxGapMs: Int64 = 1_500
    public static let liveWaterMaxDampDtMs: Int64 = 400
    public static let liveWaterUpPassRate: Double = 4.2
    public static let liveWaterDownPassRate: Double = 3.8
    public static let liveWaterUpPassMin: Double = 0.75
    public static let liveWaterUpPassMax: Double = 1.35
    public static let liveWaterDownPassMin: Double = 0.65
    public static let liveWaterDownPassMax: Double = 1.25
    public static let liveWaterUpDampFirst: Double = 0.18
    public static let liveWaterDownDampFirst: Double = 0.25
    public static let liveWaterConfirmAlpha: Double = 0.72
    public static let liveWaterOneEuroMinCutoffHz: Double = 0.35
    public static let liveWaterOneEuroBeta: Double = 0.90
    public static let liveWaterOneEuroDCutoffHz: Double = 0.70
    public static let liveWaterZeroSnapThreshold: Double = 0.05

    // --- Real-time pressure (PRESSURE): ultra-light render-only 1€ Filter ---
    public static let livePressureMaxDampDtMs: Int64 = 400
    public static let livePressureOneEuroMinCutoffHz: Double = 0.80
    public static let livePressureOneEuroBeta: Double = 1.00
    public static let livePressureOneEuroDCutoffHz: Double = 1.00

    // --- Causal live render knot thinning (eliminates 0.2 s micro-lumps) ---
    public static let liveThinFlowMinIntervalMs: Int64 = 380
    public static let liveThinPressureMinIntervalMs: Int64 = 320
    public static let liveThinFlowSignificantDelta: Double = 0.20
    public static let liveThinWaterFlowSignificantDelta: Double = 0.25
    public static let liveThinPressureSignificantDelta: Double = 0.35
    public static let liveThinFlowBendEpsilon: Double = 0.05
    public static let liveThinPressureBendEpsilon: Double = 0.10

    // --- Display-only short transient gap bridging ---
    public static let displayGapBridgeMaxMs: Int64 = 1_500

    // --- Static zero-phase smoothing & extrema-preserving decimation ---
    public static let staticSigmaFlowMs: Double = 260.0
    public static let staticSigmaPressureMs: Double = 180.0
    public static let staticSigmaTempMs: Double = 300.0
    public static let staticSigmaCumulativeMs: Double = 160.0
    public static let staticMaxDecimationGapMs: Int64 = 2_000
    public static let staticDecimationMinPoints: Int = 24
    public static let staticDecimationMaxMedianDtMs: Int64 = 500

    public init() {}

    /// Canonical 1€ adaptive low-pass filter (Casiez, Roussel, Vogel — CHI 2012).
    /// Cutoff adapts dynamically with signal speed: `fc = minCutoffHz + beta * |dx/dt|`.
    /// Strictly causal and stateless across `reset()` boundaries.
    public struct OneEuroFilter: Equatable, Sendable {
        public let minCutoffHz: Double
        public let beta: Double
        public let dCutoffHz: Double

        private var prevX: Double?
        private var prevDxHat: Double = 0.0
        private var prevTimeMs: Int64 = 0

        public init(minCutoffHz: Double, beta: Double, dCutoffHz: Double) {
            self.minCutoffHz = minCutoffHz
            self.beta = beta
            self.dCutoffHz = dCutoffHz
        }

        public mutating func reset() {
            prevX = nil
            prevDxHat = 0.0
            prevTimeMs = 0
        }

        @discardableResult
        public mutating func snapTo(timeMs: Int64, value: Double) -> Double {
            prevX = value
            prevDxHat = 0.0
            prevTimeMs = timeMs
            return value
        }

        public mutating func filter(timeMs: Int64, raw: Double) -> Double {
            guard let lastX = prevX, timeMs > prevTimeMs else {
                return snapTo(timeMs: timeMs, value: raw)
            }
            let dtSec = Double(timeMs - prevTimeMs) / 1_000.0
            let aD = Self.smoothingAlpha(cutoffHz: dCutoffHz, dtSec: dtSec)
            let dx = (raw - lastX) / dtSec
            let dxHat = aD * dx + (1.0 - aD) * prevDxHat
            let cutoff = minCutoffHz + beta * abs(dxHat)
            let a = Self.smoothingAlpha(cutoffHz: cutoff, dtSec: dtSec)
            let xHat = a * raw + (1.0 - a) * lastX
            prevX = xHat
            prevDxHat = dxHat
            prevTimeMs = timeMs
            return xHat
        }

        private static func smoothingAlpha(cutoffHz: Double, dtSec: Double) -> Double {
            guard cutoffHz > 0.0, dtSec > 0.0 else { return 1.0 }
            let tau = 1.0 / (2.0 * Double.pi * cutoffHz)
            return 1.0 / (1.0 + tau / dtSec)
        }
    }

    private struct WeightSample {
        let elapsedMs: Int64
        let rawWeightG: Double
        var cleanWeightG: Double
        var isOutlier: Bool
        let rawWeightHundredths: Int
    }

    // MARK: - Live Cup Flow (FLOW)

    public func liveCupFlow(_ points: [ShotPoint]) -> [Double?] {
        Self.liveCupFlow(points)
    }

    /// Strictly causal real-time cup flow (`g/s`) with 100% prefix invariance:
    /// for every `k <= points.count`, `liveCupFlow(Array(points.prefix(k))) == Array(liveCupFlow(points).prefix(k))`.
    public static func liveCupFlow(_ points: [ShotPoint]) -> [Double?] {
        guard !points.isEmpty else { return [] }
        var window: [WeightSample] = []
        window.reserveCapacity(16)
        var oneEuro = OneEuroFilter(
            minCutoffHz: liveFlowOneEuroMinCutoffHz,
            beta: liveFlowOneEuroBeta,
            dCutoffHz: liveFlowOneEuroDCutoffHz
        )
        var previousPoint: ShotPoint?
        var prevSlope = 0.0
        var prevFittedWeightG = 0.0
        var prevFittedMs: Int64 = 0
        var hasSlope = false
        var pendingOutlierSign = 0

        func resetState() {
            window.removeAll(keepingCapacity: true)
            oneEuro.reset()
            prevSlope = 0.0
            prevFittedWeightG = 0.0
            prevFittedMs = 0
            hasSlope = false
            pendingOutlierSign = 0
        }

        return points.map { point in
            let weightHundredths = point.weightHundredthsGram
            let lastPoint = previousPoint
            previousPoint = point

            guard point.brewing != false,
                  let weightHundredths,
                  weightHundredths >= CupFlowProjection.minValidWeightHundredths
            else {
                resetState()
                return nil
            }

            let lastWeight = lastPoint?.weightHundredthsGram
            if lastPoint == nil
                || lastWeight == nil
                || (lastWeight ?? .min) < CupFlowProjection.minValidWeightHundredths
                || point.elapsedMs <= (lastPoint?.elapsedMs ?? .min)
                || point.elapsedMs - (lastPoint?.elapsedMs ?? 0) > liveFlowMaxGapMs
                || CupFlowProjection.isWeightReset(previousWeight: lastWeight!, currentWeight: weightHundredths)
            {
                resetState()
            }

            while let first = window.first, point.elapsedMs - first.elapsedMs > liveFlowMaxGapMs {
                window.removeFirst()
            }

            var nearestBase: WeightSample?
            var bestDistance = Int64.max
            for sample in window {
                let dt = point.elapsedMs - sample.elapsedMs
                if dt >= liveFlowMinSpanMs {
                    let distance = abs(dt - liveFlowWindowMs)
                    if distance < bestDistance {
                        bestDistance = distance
                        nearestBase = sample
                    }
                }
            }

            if let nearestBase,
               CupFlowProjection.isWeightReset(
                   previousWeight: nearestBase.rawWeightHundredths,
                   currentWeight: weightHundredths
               )
            {
                resetState()
                let rawG = Double(weightHundredths) / 100.0
                window.append(
                    WeightSample(
                        elapsedMs: point.elapsedMs,
                        rawWeightG: rawG,
                        cleanWeightG: rawG,
                        isOutlier: false,
                        rawWeightHundredths: weightHundredths
                    )
                )
                return nil
            }

            let rawG = Double(weightHundredths) / 100.0
            let currentEntry: WeightSample

            if let lastEntry = window.last, hasSlope {
                let dtSec = Double(point.elapsedMs - prevFittedMs) / 1_000.0
                let predictedG = prevFittedWeightG + prevSlope * dtSec
                let residual = rawG - predictedG
                let tolerance = max(
                    liveFlowWeightSpikeMinTolG,
                    liveFlowWeightSpikeBaseG + liveFlowWeightSpikeSlopeGPerS * dtSec
                )
                if pendingOutlierSign != 0 {
                    let confirmed = signInt(residual) == pendingOutlierSign
                        && abs(rawG - lastEntry.rawWeightG) <= tolerance * 1.25
                    if confirmed {
                        let lastIdx = window.count - 1
                        window[lastIdx].cleanWeightG = window[lastIdx].rawWeightG
                        window[lastIdx].isOutlier = false
                    }
                    pendingOutlierSign = 0
                    currentEntry = WeightSample(
                        elapsedMs: point.elapsedMs,
                        rawWeightG: rawG,
                        cleanWeightG: rawG,
                        isOutlier: false,
                        rawWeightHundredths: weightHundredths
                    )
                } else if abs(residual) > tolerance {
                    let clampedG = predictedG + signDouble(residual) * (tolerance * liveFlowSpikeClampRatio)
                    pendingOutlierSign = signInt(residual)
                    currentEntry = WeightSample(
                        elapsedMs: point.elapsedMs,
                        rawWeightG: rawG,
                        cleanWeightG: clampedG,
                        isOutlier: true,
                        rawWeightHundredths: weightHundredths
                    )
                } else {
                    currentEntry = WeightSample(
                        elapsedMs: point.elapsedMs,
                        rawWeightG: rawG,
                        cleanWeightG: rawG,
                        isOutlier: false,
                        rawWeightHundredths: weightHundredths
                    )
                }
            } else {
                pendingOutlierSign = 0
                currentEntry = WeightSample(
                    elapsedMs: point.elapsedMs,
                    rawWeightG: rawG,
                    cleanWeightG: rawG,
                    isOutlier: false,
                    rawWeightHundredths: weightHundredths
                )
            }

            window.append(currentEntry)

            let lastWindowIdx = window.count - 1
            let targetCutoff = point.elapsedMs - (liveFlowWindowMs + liveFlowWindowSlackMs)
            var active: [WeightSample] = []
            active.reserveCapacity(window.count)
            for (idx, sample) in window.enumerated() {
                if (idx == lastWindowIdx || !sample.isOutlier) && sample.elapsedMs >= targetCutoff {
                    active.append(sample)
                }
            }
            if active.count < 2 || point.elapsedMs - active[0].elapsedMs < liveFlowMinSpanMs {
                active.removeAll(keepingCapacity: true)
                for (idx, sample) in window.enumerated() where idx == lastWindowIdx || !sample.isOutlier {
                    active.append(sample)
                }
            }

            guard active.count >= 2 else { return nil }
            let spanMs = point.elapsedMs - active[0].elapsedMs
            guard spanMs >= liveFlowMinSpanMs, spanMs <= liveFlowMaxGapMs else { return nil }

            let (slope, fittedNowG) = recencyWeightedFit(samples: active, nowMs: point.elapsedMs, spanMs: spanMs)
            let rawFlow = max(slope, 0.0)
            prevSlope = rawFlow
            prevFittedWeightG = fittedNowG
            prevFittedMs = point.elapsedMs
            hasSlope = true

            return max(oneEuro.filter(timeMs: point.elapsedMs, raw: rawFlow), 0.0)
        }
    }

    private static func recencyWeightedFit(
        samples: [WeightSample],
        nowMs: Int64,
        spanMs: Int64
    ) -> (slope: Double, fittedNowG: Double) {
        if samples.count == 2 {
            let a = samples[0]
            let b = samples[1]
            let dtSec = Double(b.elapsedMs - a.elapsedMs) / 1_000.0
            let slope = dtSec > 0.0 ? (b.cleanWeightG - a.cleanWeightG) / dtSec : 0.0
            return (slope, b.cleanWeightG)
        }
        let spanSec = max(Double(spanMs) / 1_000.0, 0.25)
        var sumW = 0.0
        var sumWX = 0.0
        var sumWY = 0.0
        for sample in samples {
            let x = Double(sample.elapsedMs - nowMs) / 1_000.0
            let ageFrac = min(max(Double(nowMs - sample.elapsedMs) / 1_000.0 / spanSec, 0.0), 1.0)
            let w = exp(-liveFlowRecencyDecay * ageFrac)
            sumW += w
            sumWX += w * x
            sumWY += w * sample.cleanWeightG
        }
        guard sumW > 1e-12 else { return (0.0, samples.last?.cleanWeightG ?? 0.0) }
        let meanX = sumWX / sumW
        let meanY = sumWY / sumW
        var num = 0.0
        var den = 0.0
        for sample in samples {
            let x = Double(sample.elapsedMs - nowMs) / 1_000.0
            let ageFrac = min(max(Double(nowMs - sample.elapsedMs) / 1_000.0 / spanSec, 0.0), 1.0)
            let w = exp(-liveFlowRecencyDecay * ageFrac)
            let dx = x - meanX
            num += w * dx * (sample.cleanWeightG - meanY)
            den += w * dx * dx
        }
        let slope = den > 1e-9 ? num / den : 0.0
        let fittedNowG = meanY - slope * meanX
        return (slope, fittedNowG)
    }

    // MARK: - Live Machine Water Flow (WATER_FLOW)

    public func liveWaterFlow(_ points: [ShotPoint]) -> [Double?] {
        Self.liveWaterFlow(points)
    }

    /// Strictly causal real-time machine water flow (`mL/s`) with 100% prefix invariance.
    public static func liveWaterFlow(_ points: [ShotPoint]) -> [Double?] {
        guard !points.isEmpty else { return [] }
        var oneEuro = OneEuroFilter(
            minCutoffHz: liveWaterOneEuroMinCutoffHz,
            beta: liveWaterOneEuroBeta,
            dCutoffHz: liveWaterOneEuroDCutoffHz
        )
        var previousPoint: ShotPoint?
        var prevDisplayed: Double?
        var prevDisplayedMs: Int64 = 0
        var consecutiveDampedDir = 0
        var consecutiveZeroCount = 0

        func resetState() {
            oneEuro.reset()
            prevDisplayed = nil
            consecutiveDampedDir = 0
            consecutiveZeroCount = 0
        }

        return points.map { point in
            let raw = LiveChartProjection.rawWaterFlowMlPerSecond(for: point)
            let last = previousPoint
            previousPoint = point

            guard let raw else {
                resetState()
                return nil
            }

            let segmentBreak = last == nil
                || prevDisplayed == nil
                || point.elapsedMs <= (last?.elapsedMs ?? .min)
                || point.elapsedMs - (last?.elapsedMs ?? 0) > liveWaterMaxGapMs
                || point.waterTenthsMl < (last?.waterTenthsMl ?? .min)

            if segmentBreak {
                oneEuro.snapTo(timeMs: point.elapsedMs, value: raw)
                prevDisplayed = raw
                prevDisplayedMs = point.elapsedMs
                consecutiveDampedDir = 0
                consecutiveZeroCount = raw == 0.0 ? 1 : 0
                return raw
            }

            let dtMs = point.elapsedMs - prevDisplayedMs
            if dtMs <= 0 || dtMs > liveWaterMaxDampDtMs {
                oneEuro.snapTo(timeMs: point.elapsedMs, value: raw)
                prevDisplayed = raw
                prevDisplayedMs = point.elapsedMs
                consecutiveDampedDir = 0
                consecutiveZeroCount = raw == 0.0 ? 1 : 0
                return raw
            }

            let dtSec = Double(dtMs) / 1_000.0
            let prev = prevDisplayed!
            let delta = raw - prev
            let upPass = min(max(liveWaterUpPassRate * dtSec, liveWaterUpPassMin), liveWaterUpPassMax)
            let downPass = min(max(liveWaterDownPassRate * dtSec, liveWaterDownPassMin), liveWaterDownPassMax)

            consecutiveZeroCount = raw == 0.0 ? consecutiveZeroCount + 1 : 0

            let rawDespiked: Double
            if delta >= 0.0 && delta <= upPass {
                consecutiveDampedDir = 0
                rawDespiked = raw
            } else if delta < 0.0 && -delta <= downPass {
                consecutiveDampedDir = 0
                rawDespiked = raw
            } else if delta > upPass {
                if consecutiveDampedDir >= 2 {
                    rawDespiked = raw
                } else if consecutiveDampedDir == 1 {
                    rawDespiked = prev + delta * liveWaterConfirmAlpha
                } else {
                    rawDespiked = prev + delta * liveWaterUpDampFirst
                }
                consecutiveDampedDir = consecutiveDampedDir > 0 ? consecutiveDampedDir + 1 : 1
            } else {
                if consecutiveDampedDir <= -2 {
                    rawDespiked = raw
                } else if consecutiveDampedDir == -1 {
                    rawDespiked = raw == 0.0 ? 0.0 : prev + delta * liveWaterConfirmAlpha
                } else {
                    rawDespiked = prev + delta * liveWaterDownDampFirst
                }
                consecutiveDampedDir = consecutiveDampedDir < 0 ? consecutiveDampedDir - 1 : -1
            }
            let despiked = max(rawDespiked, 0.0)

            let displayed: Double
            if raw == 0.0 && consecutiveZeroCount >= 2 {
                displayed = oneEuro.snapTo(timeMs: point.elapsedMs, value: 0.0)
            } else {
                let filtered = max(oneEuro.filter(timeMs: point.elapsedMs, raw: despiked), 0.0)
                if raw == 0.0 && filtered < liveWaterZeroSnapThreshold {
                    displayed = oneEuro.snapTo(timeMs: point.elapsedMs, value: 0.0)
                } else {
                    displayed = filtered
                }
            }

            prevDisplayed = displayed
            prevDisplayedMs = point.elapsedMs
            return displayed
        }
    }

    // MARK: - Live Pressure & Causal Render Knot Thinning

    public func livePressureSegment(
        _ segment: [ChartValue],
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue] {
        Self.livePressureSegment(segment, pauseBaselineMs: pauseBaselineMs)
    }

    /// Ultra-light render-only causal 1€ Filter for live `.pressure` curves (100% prefix-invariant).
    public static func livePressureSegment(
        _ segment: [ChartValue],
        pauseBaselineMs: Set<Int64> = []
    ) -> [ChartValue] {
        guard segment.count > 1 else { return segment }
        var oneEuro = OneEuroFilter(
            minCutoffHz: livePressureOneEuroMinCutoffHz,
            beta: livePressureOneEuroBeta,
            dCutoffHz: livePressureOneEuroDCutoffHz
        )
        var out: [ChartValue] = []
        out.reserveCapacity(segment.count)
        var prevMs = segment[0].elapsedMs
        var prevPaused = pauseBaselineMs.contains(prevMs)
        oneEuro.snapTo(timeMs: prevMs, value: segment[0].value)
        out.append(segment[0])

        for i in 1..<segment.count {
            let pt = segment[i]
            let paused = pauseBaselineMs.contains(pt.elapsedMs)
            let dtMs = pt.elapsedMs - prevMs
            let value: Double
            if paused || prevPaused || dtMs <= 0 || dtMs > livePressureMaxDampDtMs {
                value = oneEuro.snapTo(timeMs: pt.elapsedMs, value: pt.value)
            } else {
                value = oneEuro.filter(timeMs: pt.elapsedMs, raw: pt.value)
            }
            out.append(ChartValue(elapsedMs: pt.elapsedMs, value: value, estimated: pt.estimated))
            prevMs = pt.elapsedMs
            prevPaused = paused
        }
        return out
    }

    public func prepareLiveRenderSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        pauseBaselineMs: Set<Int64>
    ) -> [ChartValue] {
        Self.prepareLiveRenderSegment(segment, metric: metric, pauseBaselineMs: pauseBaselineMs)
    }

    /// Applies render-only live pressure 1€ filtering and causal knot thinning for dense 5 Hz segments.
    public static func prepareLiveRenderSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        pauseBaselineMs: Set<Int64> = []
    ) -> [ChartValue] {
        guard segment.count > 1 else { return segment }
        let prepared = metric == .pressure
            ? livePressureSegment(segment, pauseBaselineMs: pauseBaselineMs)
            : segment
        switch metric {
        case .flow:
            return thinLiveRenderSegment(
                prepared,
                minIntervalMs: liveThinFlowMinIntervalMs,
                significantDelta: liveThinFlowSignificantDelta,
                bendEpsilon: liveThinFlowBendEpsilon,
                anchorTimesMs: []
            )
        case .waterFlow:
            return thinLiveRenderSegment(
                prepared,
                minIntervalMs: liveThinFlowMinIntervalMs,
                significantDelta: liveThinWaterFlowSignificantDelta,
                bendEpsilon: liveThinFlowBendEpsilon,
                anchorTimesMs: []
            )
        case .pressure:
            return thinLiveRenderSegment(
                prepared,
                minIntervalMs: liveThinPressureMinIntervalMs,
                significantDelta: liveThinPressureSignificantDelta,
                bendEpsilon: liveThinPressureBendEpsilon,
                anchorTimesMs: pauseBaselineMs
            )
        case .water, .weight, .yield, .temperature, .leverOpening:
            return prepared
        }
    }

    internal static func thinLiveRenderSegment(
        _ segment: [ChartValue],
        minIntervalMs: Int64,
        significantDelta: Double,
        bendEpsilon: Double,
        anchorTimesMs: Set<Int64>
    ) -> [ChartValue] {
        let n = segment.count
        guard n > 3 else { return segment }
        var out: [ChartValue] = []
        out.reserveCapacity(n)
        var lastCommittedIdx = 0
        out.append(segment[0])

        var i = 1
        while i < n - 1 {
            let prev = segment[lastCommittedIdx]
            let curr = segment[i]
            let prevAnchored = anchorTimesMs.contains(prev.elapsedMs)
            let currAnchored = anchorTimesMs.contains(curr.elapsedMs)
            let nextAnchored = anchorTimesMs.contains(segment[i + 1].elapsedMs)
            let dt = curr.elapsedMs - prev.elapsedMs
            let dv = abs(curr.value - prev.value)

            let mustCommit = dt >= minIntervalMs
                || dv >= significantDelta
                || currAnchored
                || prevAnchored != currAnchored
                || currAnchored != nextAnchored

            if mustCommit {
                if i - lastCommittedIdx > 1 {
                    let cornerIdx = maxDeviationIndex(
                        segment: segment,
                        start: lastCommittedIdx,
                        end: i,
                        epsilon: bendEpsilon
                    )
                    if cornerIdx >= 0 {
                        out.append(segment[cornerIdx])
                    }
                }
                out.append(curr)
                lastCommittedIdx = i
            }
            i += 1
        }

        if n - 1 - lastCommittedIdx > 1 {
            let cornerIdx = maxDeviationIndex(
                segment: segment,
                start: lastCommittedIdx,
                end: n - 1,
                epsilon: bendEpsilon
            )
            if cornerIdx >= 0 {
                out.append(segment[cornerIdx])
            }
        }
        out.append(segment[n - 1])
        return out
    }

    private static func maxDeviationIndex(
        segment: [ChartValue],
        start: Int,
        end: Int,
        epsilon: Double
    ) -> Int {
        let a = segment[start]
        let b = segment[end]
        let dt = Double(b.elapsedMs - a.elapsedMs)
        guard dt > 0.0 else { return -1 }
        var bestIdx = -1
        var bestErr = epsilon
        for k in (start + 1)..<end {
            let p = segment[k]
            let frac = Double(p.elapsedMs - a.elapsedMs) / dt
            let interp = a.value + (b.value - a.value) * frac
            let err = abs(p.value - interp)
            if err > bestErr {
                bestErr = err
                bestIdx = k
            }
        }
        return bestIdx
    }

    // MARK: - Short Transient Dropout Gap Bridging

    public func bridgeShortDisplayGaps(
        _ segments: [[ChartValue]],
        nonBrewingBreakMs: [Int64],
        maxGapMs: Int64
    ) -> [[ChartValue]] {
        Self.bridgeShortDisplayGaps(
            segments,
            nonBrewingBreakMs: nonBrewingBreakMs,
            maxGapMs: maxGapMs
        )
    }

    /// Display-only bridging for transient dropouts (`1...maxGapMs`, default `1500 ms`) inside continuous brewing.
    /// Strictly leaves `> maxGapMs` (`1501 ms`) disconnects and any `brewing == false` pause boundary disconnected.
    public static func bridgeShortDisplayGaps(
        _ segments: [[ChartValue]],
        nonBrewingBreakMs: [Int64] = [],
        maxGapMs: Int64 = displayGapBridgeMaxMs
    ) -> [[ChartValue]] {
        guard segments.count > 1 else { return segments }
        let sortedBreaks = nonBrewingBreakMs.count <= 1 ? nonBrewingBreakMs : nonBrewingBreakMs.sorted()
        var merged: [[ChartValue]] = []
        merged.reserveCapacity(segments.count)

        for segment in segments where !segment.isEmpty {
            if !merged.isEmpty,
               let prevEnd = merged[merged.count - 1].last?.elapsedMs,
               let nextStart = segment.first?.elapsedMs
            {
                let gap = nextStart - prevEnd
                if gap >= 1 && gap <= maxGapMs && !hasBreakInRange(sortedBreaks: sortedBreaks, startMs: prevEnd, endMs: nextStart) {
                    merged[merged.count - 1].append(contentsOf: segment)
                    continue
                }
            }
            merged.append(segment)
        }
        return merged
    }

    private static func hasBreakInRange(
        sortedBreaks: [Int64],
        startMs: Int64,
        endMs: Int64
    ) -> Bool {
        guard !sortedBreaks.isEmpty else { return false }
        var lo = 0
        var hi = sortedBreaks.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if sortedBreaks[mid] < startMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo < sortedBreaks.count && sortedBreaks[lo] <= endMs
    }

    // MARK: - Static Zero-Phase Smoothing & Extrema-Preserving RDP

    public func smoothStaticSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        decimate: Bool
    ) -> [ChartValue] {
        Self.smoothStaticSegment(segment, metric: metric, decimate: decimate)
    }

    /// Static review pipeline (history / comparison / share card):
    /// 1) Conditional 3-point Hampel spike rejection (0 phase shift)
    /// 2) Symmetric time-domain reflected Gaussian zero-phase smoothing (`0.0 ms` peak shift)
    /// 3) Extrema-preserving light RDP decimation for dense 5 Hz shots
    /// `.leverOpening` is strictly exempt and returned verbatim.
    public static func smoothStaticSegment(
        _ segment: [ChartValue],
        metric: LiveChartMetric,
        decimate: Bool = true
    ) -> [ChartValue] {
        guard metric != .leverOpening, segment.count > 2 else { return segment }
        let isCumulative = metric == .water || metric == .weight || metric == .yield
        if isCumulative && segment.count < 5 {
            return segment
        }

        let despiked = conditionalHampel(segment, threshold: hampelThreshold(for: metric))
        let sigmaMs = staticSigmaMs(for: metric)
        let smoothed = zeroPhaseGaussian(
            despiked,
            sigmaMs: sigmaMs,
            nonNegative: metric.anchorZero && segment.allSatisfy { $0.value >= 0.0 }
        )
        if !decimate || !shouldDecimateStatic(smoothed) {
            return smoothed
        }
        return decimatePreservingExtrema(
            smoothed,
            epsilon: decimationEpsilon(for: smoothed, metric: metric)
        )
    }

    internal static func zeroPhaseGaussian(
        _ segment: [ChartValue],
        sigmaMs: Double,
        nonNegative: Bool = false
    ) -> [ChartValue] {
        let n = segment.count
        guard n > 2, sigmaMs > 0.0 else { return segment }
        let radiusMs = sigmaMs * 3.0
        let invTwoSigmaSq = 1.0 / (2.0 * sigmaMs * sigmaMs)
        let t0 = Double(segment[0].elapsedMs)
        let tEnd = Double(segment[n - 1].elapsedMs)
        let v0 = segment[0].value
        let vEnd = segment[n - 1].value

        var result: [ChartValue] = []
        result.reserveCapacity(n)
        result.append(segment[0])

        for i in 1..<(n - 1) {
            let ti = Double(segment[i].elapsedMs)
            var sumW = 0.0
            var sumWV = 0.0
            for j in 0..<n {
                let tj = Double(segment[j].elapsedMs)
                let vj = segment[j].value
                let dt = tj - ti
                if abs(dt) <= radiusMs {
                    let w = exp(-dt * dt * invTwoSigmaSq)
                    sumW += w
                    sumWV += w * vj
                }
                if ti - t0 < radiusMs && j > 0 {
                    let reflT = 2.0 * t0 - tj
                    let dtRefl = reflT - ti
                    if abs(dtRefl) <= radiusMs {
                        let reflV = 2.0 * v0 - vj
                        let w = exp(-dtRefl * dtRefl * invTwoSigmaSq)
                        sumW += w
                        sumWV += w * reflV
                    }
                }
                if tEnd - ti < radiusMs && j < n - 1 {
                    let reflT = 2.0 * tEnd - tj
                    let dtRefl = reflT - ti
                    if abs(dtRefl) <= radiusMs {
                        let reflV = 2.0 * vEnd - vj
                        let w = exp(-dtRefl * dtRefl * invTwoSigmaSq)
                        sumW += w
                        sumWV += w * reflV
                    }
                }
            }
            var smoothedVal = sumW > 1e-12 ? (sumWV / sumW) : segment[i].value
            if nonNegative {
                smoothedVal = max(smoothedVal, 0.0)
            }
            result.append(ChartValue(elapsedMs: segment[i].elapsedMs, value: smoothedVal, estimated: segment[i].estimated))
        }

        result.append(segment[n - 1])
        return result
    }

    internal static func decimatePreservingExtrema(
        _ segment: [ChartValue],
        epsilon: Double,
        maxGapMs: Int64 = staticMaxDecimationGapMs
    ) -> [ChartValue] {
        let n = segment.count
        guard n > 3, epsilon > 0.0 else { return segment }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true
        keep[n - 1] = true

        var minIdx = 0
        var maxIdx = 0
        for i in 1..<n {
            if segment[i].value < segment[minIdx].value { minIdx = i }
            if segment[i].value > segment[maxIdx].value { maxIdx = i }
        }
        keep[minIdx] = true
        keep[maxIdx] = true

        let prominenceFloor = epsilon * 2.0
        for i in 1..<(n - 1) {
            let prev = segment[i - 1].value
            let curr = segment[i].value
            let next = segment[i + 1].value
            let isPeak = curr >= prev && curr >= next && (curr > prev || curr > next)
            let isValley = curr <= prev && curr <= next && (curr < prev || curr < next)
            if isPeak || isValley {
                let lo = max(0, i - 5)
                let hi = min(n - 1, i + 5)
                var maxDiff = 0.0
                for k in lo...hi {
                    maxDiff = max(maxDiff, abs(curr - segment[k].value))
                }
                if maxDiff >= prominenceFloor {
                    keep[i] = true
                }
            }
        }

        var anchorStart = 0
        while anchorStart < n - 1 {
            var anchorEnd = anchorStart + 1
            while anchorEnd < n - 1 && !keep[anchorEnd] {
                anchorEnd += 1
            }
            rdpMark(
                segment: segment,
                start: anchorStart,
                end: anchorEnd,
                epsilon: epsilon,
                maxGapMs: maxGapMs,
                keep: &keep
            )
            anchorStart = anchorEnd
        }

        var out: [ChartValue] = []
        out.reserveCapacity(n)
        for i in 0..<n where keep[i] {
            out.append(segment[i])
        }
        return out
    }

    private static func rdpMark(
        segment: [ChartValue],
        start: Int,
        end: Int,
        epsilon: Double,
        maxGapMs: Int64,
        keep: inout [Bool]
    ) {
        guard end - start > 1 else { return }
        let a = segment[start]
        let b = segment[end]
        let dt = Double(b.elapsedMs - a.elapsedMs)
        var bestIdx = -1
        var bestErr = -1.0
        for i in (start + 1)..<end {
            let p = segment[i]
            let frac = dt > 0.0 ? Double(p.elapsedMs - a.elapsedMs) / dt : 0.0
            let interp = a.value + (b.value - a.value) * frac
            let err = abs(p.value - interp)
            if err > bestErr {
                bestErr = err
                bestIdx = i
            }
        }
        if bestIdx != -1 && (bestErr > epsilon || b.elapsedMs - a.elapsedMs > maxGapMs) {
            keep[bestIdx] = true
            rdpMark(segment: segment, start: start, end: bestIdx, epsilon: epsilon, maxGapMs: maxGapMs, keep: &keep)
            rdpMark(segment: segment, start: bestIdx, end: end, epsilon: epsilon, maxGapMs: maxGapMs, keep: &keep)
        }
    }

    private static func shouldDecimateStatic(_ segment: [ChartValue]) -> Bool {
        guard segment.count >= staticDecimationMinPoints else { return false }
        var dts: [Int64] = []
        dts.reserveCapacity(segment.count - 1)
        for i in 0..<(segment.count - 1) {
            dts.append(segment[i + 1].elapsedMs - segment[i].elapsedMs)
        }
        dts.sort()
        return dts[dts.count / 2] <= staticDecimationMaxMedianDtMs
    }

    private static func conditionalHampel(_ segment: [ChartValue], threshold: Double) -> [ChartValue] {
        guard segment.count >= 3 else { return segment }
        var out = segment
        for i in 1..<(segment.count - 1) {
            let a = segment[i - 1].value
            let b = segment[i].value
            let c = segment[i + 1].value
            let med = median3(a, b, c)
            if abs(b - med) > threshold {
                out[i] = ChartValue(elapsedMs: segment[i].elapsedMs, value: med, estimated: segment[i].estimated)
            }
        }
        return out
    }

    private static func median3(_ a: Double, _ b: Double, _ c: Double) -> Double {
        max(min(a, b), min(max(a, b), c))
    }

    private static func hampelThreshold(for metric: LiveChartMetric) -> Double {
        switch metric {
        case .flow, .waterFlow: return 0.35
        case .pressure: return 0.45
        case .temperature: return 0.35
        case .water, .weight, .yield: return 0.60
        case .leverOpening: return .infinity
        }
    }

    private static func staticSigmaMs(for metric: LiveChartMetric) -> Double {
        switch metric {
        case .flow, .waterFlow: return staticSigmaFlowMs
        case .pressure: return staticSigmaPressureMs
        case .temperature: return staticSigmaTempMs
        case .water, .weight, .yield: return staticSigmaCumulativeMs
        case .leverOpening: return 0.0
        }
    }

    private static func decimationEpsilon(for segment: [ChartValue], metric: LiveChartMetric) -> Double {
        let minV = segment.map(\.value).min() ?? 0.0
        let maxV = segment.map(\.value).max() ?? 0.0
        let span = max(maxV - minV, 1.0)
        let floor: Double
        switch metric {
        case .flow, .waterFlow: floor = 0.025
        case .pressure, .temperature: floor = 0.04
        case .water, .weight, .yield: floor = 0.06
        case .leverOpening: floor = 0.0
        }
        return max(floor, span * 0.008)
    }

    private static func signInt(_ x: Double) -> Int {
        if x > 0.0 { return 1 }
        if x < 0.0 { return -1 }
        return 0
    }

    private static func signDouble(_ x: Double) -> Double {
        if x > 0.0 { return 1.0 }
        if x < 0.0 { return -1.0 }
        return 0.0
    }
}
