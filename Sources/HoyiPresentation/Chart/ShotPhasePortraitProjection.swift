import Foundation
import HoyiData

/// Single observed sample projected onto the Pressure–Flow (`P–Q`) phase portrait plane.
///
/// Carries BOTH:
/// - Smoothed `(smoothedWaterFlowMlPerSec, smoothedPressureBar)` from `ShotPhysicsAnalysis` for fluid trajectory drawing
/// - Raw unsmoothed `(rawWaterFlowMlPerSec, rawPressureBar, leverOpeningPercent, beverageGrams, weightGrams)` for
///   zero-interpolation scrub readouts and bidirectional video sync.
public struct PhasePortraitPoint: Equatable, Identifiable, Sendable {
    public let index: Int
    public let elapsedMs: Int64
    public let smoothedWaterFlowMlPerSec: Double
    public let smoothedPressureBar: Double
    public let rawWaterFlowMlPerSec: Double
    public let rawPressureBar: Double
    public let leverOpeningPercent: Int?
    public let beverageGrams: Double?
    public let weightGrams: Double?
    public let waterMl: Double
    public let temperatureC: Double
    public let brewing: Bool
    public let inEffectiveZone: Bool
    public let resistanceBarPerMlS: Double?
    public let isChannelSpike: Bool
    /// Clamped 4-band stage index (`0...3`) aligned with `theme.stageColors`.
    public let stageBand: Int

    public var id: Int { index }
    public var elapsedSeconds: Double { Double(elapsedMs) / 1_000.0 }

    public init(
        index: Int,
        elapsedMs: Int64,
        smoothedWaterFlowMlPerSec: Double,
        smoothedPressureBar: Double,
        rawWaterFlowMlPerSec: Double,
        rawPressureBar: Double,
        leverOpeningPercent: Int?,
        beverageGrams: Double?,
        weightGrams: Double?,
        waterMl: Double,
        temperatureC: Double,
        brewing: Bool,
        inEffectiveZone: Bool,
        resistanceBarPerMlS: Double?,
        isChannelSpike: Bool,
        stageBand: Int
    ) {
        self.index = index
        self.elapsedMs = elapsedMs
        self.smoothedWaterFlowMlPerSec = smoothedWaterFlowMlPerSec.isFinite ? max(0.0, smoothedWaterFlowMlPerSec) : 0.0
        self.smoothedPressureBar = smoothedPressureBar.isFinite ? max(0.0, smoothedPressureBar) : 0.0
        self.rawWaterFlowMlPerSec = rawWaterFlowMlPerSec.isFinite ? max(0.0, rawWaterFlowMlPerSec) : 0.0
        self.rawPressureBar = rawPressureBar.isFinite ? max(0.0, rawPressureBar) : 0.0
        self.leverOpeningPercent = leverOpeningPercent
        self.beverageGrams = beverageGrams
        self.weightGrams = weightGrams
        self.waterMl = waterMl.isFinite ? max(0.0, waterMl) : 0.0
        self.temperatureC = temperatureC.isFinite ? temperatureC : 0.0
        self.brewing = brewing
        self.inEffectiveZone = inEffectiveZone
        if let r = resistanceBarPerMlS, r.isFinite {
            self.resistanceBarPerMlS = r
        } else {
            self.resistanceBarPerMlS = nil
        }
        self.isChannelSpike = isChannelSpike
        self.stageBand = min(3, max(0, stageBand))
    }
}

/// Pure-function Pressure–Flow (`P–Q`) phase portrait projection with iso-resistance guides
/// and bidirectional video / `HorizontalChartScrubOverlay` cursor snapping.
public struct ShotPhasePortraitProjection: Equatable, Sendable {
    public static let defaultIsoResistanceLines: [Double] = [2.0, 4.0, 6.0, 10.0]
    public static let fixedMaxPressureAxisBar: Double = 12.0
    public static let minimumMaxFlowAxisMlPerSec: Double = 4.0

    /// Terminal `(flow, pressure)` endpoint of an iso-resistance ray `P = R * Q` starting at `(0, 0)`.
    public struct IsoResistanceRay: Equatable, Sendable {
        public let resistanceBarPerMlS: Double
        public let endFlowMlPerSec: Double
        public let endPressureBar: Double

        public init(resistanceBarPerMlS: Double, endFlowMlPerSec: Double, endPressureBar: Double) {
            self.resistanceBarPerMlS = resistanceBarPerMlS
            self.endFlowMlPerSec = endFlowMlPerSec
            self.endPressureBar = endPressureBar
        }
    }

    public let points: [PhasePortraitPoint]
    public let maxFlowAxis: Double
    public let maxPressureAxis: Double
    public let isoResistanceLines: [Double]
    public let timeStartMs: Int64
    public let timeEndMs: Int64

    public var isEmpty: Bool { points.isEmpty }
    public var durationMs: Int64 { max(0, timeEndMs - timeStartMs) }
    public var hasEffectiveZonePoints: Bool { points.contains(where: \.inEffectiveZone) }
    public var channelSpikeIndices: [Int] { points.indices.filter { points[$0].isChannelSpike } }

    /// Clipped iso-resistance guide rays within `[0, maxFlowAxis] × [0, maxPressureAxis]`.
    public var isoResistanceRays: [IsoResistanceRay] {
        isoResistanceLines.compactMap { resistance in
            guard resistance.isFinite, resistance > 0.0 else { return nil }
            let flowAtTop = maxPressureAxis / resistance
            let endFlow = min(maxFlowAxis, flowAtTop)
            let endPressure = min(maxPressureAxis, resistance * endFlow)
            guard endFlow.isFinite, endPressure.isFinite else { return nil }
            return IsoResistanceRay(
                resistanceBarPerMlS: resistance,
                endFlowMlPerSec: endFlow,
                endPressureBar: endPressure
            )
        }
    }

    public init(
        points: [PhasePortraitPoint],
        maxFlowAxis: Double,
        maxPressureAxis: Double = ShotPhasePortraitProjection.fixedMaxPressureAxisBar,
        isoResistanceLines: [Double] = ShotPhasePortraitProjection.defaultIsoResistanceLines,
        timeStartMs: Int64,
        timeEndMs: Int64
    ) {
        self.points = points
        let safeFlow = maxFlowAxis.isFinite ? max(Self.minimumMaxFlowAxisMlPerSec, maxFlowAxis) : Self.minimumMaxFlowAxisMlPerSec
        let safePressure = maxPressureAxis.isFinite && maxPressureAxis > 0.0
            ? maxPressureAxis
            : Self.fixedMaxPressureAxisBar
        self.maxFlowAxis = safeFlow
        self.maxPressureAxis = safePressure
        self.isoResistanceLines = isoResistanceLines
        self.timeStartMs = timeStartMs
        self.timeEndMs = max(timeStartMs, timeEndMs)
    }

    /// Builds a safe, finite `P–Q` phase portrait projection from raw `ShotPoint` samples,
    /// precomputed `ShotPhysicsAnalysis`, and optional persisted `ShotStageMarker`s.
    public static func build(
        points: [ShotPoint],
        analysis: ShotPhysicsAnalysis,
        stageMarkers: [ShotStageMarker] = []
    ) -> ShotPhasePortraitProjection {
        let sorted = normalizePoints(points)
        guard !sorted.isEmpty else {
            return ShotPhasePortraitProjection(
                points: [],
                maxFlowAxis: minimumMaxFlowAxisMlPerSec,
                maxPressureAxis: fixedMaxPressureAxisBar,
                isoResistanceLines: defaultIsoResistanceLines,
                timeStartMs: 0,
                timeEndMs: 0
            )
        }

        let timeStartMs = sorted.first?.elapsedMs ?? 0
        let timeEndMs = sorted.last?.elapsedMs ?? timeStartMs

        // Fast-path direct 1:1 alignment when analysis.series matches sorted points;
        // otherwise fall back to elapsedMs lookup so mismatched inputs never crash.
        let directAligned: Bool = {
            guard analysis.series.count == sorted.count else { return false }
            for idx in sorted.indices where analysis.series[idx].elapsedMs != sorted[idx].elapsedMs {
                return false
            }
            return true
        }()
        let seriesByElapsedMs: [Int64: ShotPhysicsSeriesPoint] = directAligned
            ? [:]
            : Dictionary(
                analysis.series.map { ($0.elapsedMs, $0) },
                uniquingKeysWith: { _, latest in latest }
            )

        let sortedMarkers = stageMarkers
            .filter { $0.stageNumber >= 1 && $0.elapsedMs >= 0 }
            .sorted { lhs, rhs in
                if lhs.elapsedMs != rhs.elapsedMs { return lhs.elapsedMs < rhs.elapsedMs }
                return lhs.stageNumber < rhs.stageNumber
            }

        let sortedTransitions = analysis.summary.estimatedStageTransitions.sorted { lhs, rhs in
            if lhs.startSeconds != rhs.startSeconds { return lhs.startSeconds < rhs.startSeconds }
            return lhs.stageIndex < rhs.stageIndex
        }

        var projected: [PhasePortraitPoint] = []
        projected.reserveCapacity(sorted.count)
        var observedMaxFlow = 0.0

        for idx in sorted.indices {
            let raw = sorted[idx]
            let phys: ShotPhysicsSeriesPoint? = directAligned
                ? analysis.series[idx]
                : seriesByElapsedMs[raw.elapsedMs]

            let rawP = max(0.0, Double(raw.pressureTenthsBar) / 10.0)
            let rawQ = max(0.0, Double(raw.machineFlowTenthsMlPerSecond) / 10.0)
            let smoothP = phys.map { $0.smoothedPressureBar.isFinite ? max(0.0, $0.smoothedPressureBar) : rawP } ?? rawP
            let smoothQ = phys.map { $0.smoothedWaterFlowMlPerSec.isFinite ? max(0.0, $0.smoothedWaterFlowMlPerSec) : rawQ } ?? rawQ

            let leverOpening: Int?
            if raw.brewing != false,
               let rawLever = raw.leverOpeningPercent,
               (0...100).contains(rawLever) {
                leverOpening = rawLever
            } else {
                leverOpening = nil
            }

            let stageBand = resolveStageBand(
                elapsedMs: raw.elapsedMs,
                timeStartMs: timeStartMs,
                timeEndMs: timeEndMs,
                stageMarkers: sortedMarkers,
                estimatedTransitions: sortedTransitions
            )

            observedMaxFlow = max(observedMaxFlow, max(smoothQ, rawQ))

            projected.append(
                PhasePortraitPoint(
                    index: idx,
                    elapsedMs: raw.elapsedMs,
                    smoothedWaterFlowMlPerSec: smoothQ,
                    smoothedPressureBar: smoothP,
                    rawWaterFlowMlPerSec: rawQ,
                    rawPressureBar: rawP,
                    leverOpeningPercent: leverOpening,
                    beverageGrams: raw.beverageHundredthsGram.map { Double($0) / 100.0 },
                    weightGrams: raw.weightHundredthsGram.map { Double($0) / 100.0 },
                    waterMl: max(0.0, Double(raw.waterTenthsMl) / 10.0),
                    temperatureC: raw.displayTemperatureC,
                    brewing: raw.brewing != false,
                    inEffectiveZone: phys?.inEffectiveZone ?? false,
                    resistanceBarPerMlS: phys?.puckResistanceBarPerMlS,
                    isChannelSpike: phys?.isChannelSpike ?? false,
                    stageBand: stageBand
                )
            )
        }

        let maxFlowAxis: Double
        if observedMaxFlow.isFinite && observedMaxFlow > 0.0 {
            let padded = ceil((observedMaxFlow * 1.10) * 2.0) / 2.0
            maxFlowAxis = max(minimumMaxFlowAxisMlPerSec, padded.isFinite ? padded : minimumMaxFlowAxisMlPerSec)
        } else {
            maxFlowAxis = minimumMaxFlowAxisMlPerSec
        }

        return ShotPhasePortraitProjection(
            points: projected,
            maxFlowAxis: maxFlowAxis,
            maxPressureAxis: fixedMaxPressureAxisBar,
            isoResistanceLines: defaultIsoResistanceLines,
            timeStartMs: timeStartMs,
            timeEndMs: timeEndMs
        )
    }

    // MARK: - Bidirectional Video & Scrub Cursor Snapping

    /// Snaps `elapsedMs` (e.g. from `ShotVideoPlaybackPanelView`) to the nearest observed point index.
    public func nearestIndex(forElapsedMs elapsedMs: Int64) -> Int? {
        guard !points.isEmpty else { return nil }
        if points.count == 1 { return 0 }
        if elapsedMs <= points[0].elapsedMs { return 0 }
        if elapsedMs >= points[points.count - 1].elapsedMs { return points.count - 1 }

        var lo = 0
        var hi = points.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if points[mid].elapsedMs < elapsedMs {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        if lo == 0 { return 0 }
        let currDist = UInt64(points[lo].elapsedMs - elapsedMs)
        let prevDist = UInt64(elapsedMs - points[lo - 1].elapsedMs)
        return prevDist <= currDist ? (lo - 1) : lo
    }

    /// Maps a horizontal scrub fraction `normalizedX` (`0...1`, from `HorizontalChartScrubOverlay`)
    /// chronologically along `[timeStartMs, timeEndMs]` and snaps to the nearest observed point index.
    public func nearestIndex(forNormalizedX normalizedX: Double) -> Int? {
        guard !points.isEmpty, normalizedX.isFinite else { return nil }
        if points.count == 1 || timeEndMs <= timeStartMs { return 0 }

        let clamped = min(max(normalizedX, 0.0), 1.0)
        let span = Double(timeEndMs - timeStartMs)
        let targetMs = timeStartMs + Int64((span * clamped).rounded())
        return nearestIndex(forElapsedMs: targetMs)
    }

    /// Snaps a 2D plot coordinate `(flowMlPerSec, pressureBar)` to the nearest point index
    /// using normalized axis Euclidean distance.
    public func nearestIndex(forPlotPoint flowMlPerSec: Double, pressureBar: Double) -> Int? {
        guard !points.isEmpty, flowMlPerSec.isFinite, pressureBar.isFinite else { return nil }
        let flowScale = max(maxFlowAxis, 1e-6)
        let pressureScale = max(maxPressureAxis, 1e-6)

        var bestIdx = 0
        var bestDistSq = Double.infinity
        for idx in points.indices {
            let df = (points[idx].smoothedWaterFlowMlPerSec - flowMlPerSec) / flowScale
            let dp = (points[idx].smoothedPressureBar - pressureBar) / pressureScale
            let distSq = df * df + dp * dp
            if distSq < bestDistSq {
                bestDistSq = distSq
                bestIdx = idx
            }
        }
        return bestIdx
    }

    /// Inverse of `nearestIndex(forNormalizedX:)` mapping an elapsed timestamp into `[0, 1]`.
    public func normalizedX(forElapsedMs elapsedMs: Int64) -> Double {
        guard timeEndMs > timeStartMs else { return 0.0 }
        let raw = Double(elapsedMs - timeStartMs) / Double(timeEndMs - timeStartMs)
        guard raw.isFinite else { return 0.0 }
        return min(max(raw, 0.0), 1.0)
    }

    // MARK: - Private Helpers

    private static func normalizePoints(_ points: [ShotPoint]) -> [ShotPoint] {
        var strictlyOrdered = true
        for idx in points.indices {
            if points[idx].elapsedMs < 0 {
                strictlyOrdered = false
                break
            }
            if idx > 0 && points[idx].elapsedMs <= points[idx - 1].elapsedMs {
                strictlyOrdered = false
                break
            }
        }
        if strictlyOrdered {
            return points
        }

        var dedup: [ShotPoint] = []
        dedup.reserveCapacity(points.count)
        for pt in points.sorted(by: { $0.elapsedMs < $1.elapsedMs }) where pt.elapsedMs >= 0 {
            if let last = dedup.last, last.elapsedMs == pt.elapsedMs {
                dedup[dedup.count - 1] = pt
            } else {
                dedup.append(pt)
            }
        }
        return dedup
    }

    private static func resolveStageBand(
        elapsedMs: Int64,
        timeStartMs: Int64,
        timeEndMs: Int64,
        stageMarkers: [ShotStageMarker],
        estimatedTransitions: [EstimatedStageTransition]
    ) -> Int {
        // 1. Explicit persisted Advanced Mode hot-switch markers take precedence.
        if !stageMarkers.isEmpty {
            var activeStageNumber = 1
            for marker in stageMarkers {
                if marker.elapsedMs <= elapsedMs {
                    activeStageNumber = marker.stageNumber
                } else {
                    break
                }
            }
            return max(0, activeStageNumber - 1) % 4
        }

        // 2. Software-estimated water-threshold transitions when curve reference was provided.
        if !estimatedTransitions.isEmpty {
            let elapsedSec = Double(elapsedMs) / 1_000.0
            var activeStageIndex = estimatedTransitions[0].stageIndex
            for transition in estimatedTransitions {
                if elapsedSec + 1e-6 >= transition.startSeconds {
                    activeStageIndex = transition.stageIndex
                } else {
                    break
                }
            }
            return max(0, activeStageIndex - 1) % 4
        }

        // 3. Chronological 4-quartile band fallback so loop direction stays readable.
        guard timeEndMs > timeStartMs else { return 0 }
        let fraction = Double(elapsedMs - timeStartMs) / Double(timeEndMs - timeStartMs)
        guard fraction.isFinite else { return 0 }
        return min(3, max(0, Int(floor(fraction * 4.0))))
    }
}
