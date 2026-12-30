import Foundation
import HoyiData

/// Provenance of the mass value reported at a single-shot historical scrub observation.
public enum SingleShotBeverageProvenance: Equatable, Hashable, Sendable {
    /// Net beverage weight confirmed by `BeverageWeightEstimator` (`BeverageWeightSource.confirmed`).
    case confirmed
    /// Net beverage weight estimated by `BeverageWeightEstimator` (`BeverageWeightSource.estimated`).
    case estimated
    /// No net beverage sidecar value at this observation; showing raw scale weight directly.
    case rawScaleFallback
    /// Neither net beverage nor raw scale weight is available (or yield/weight metric is hidden).
    case none
}

/// Zero-interpolation raw measurement snapshot snapped to one observed `ShotPoint`.
public struct SingleShotScrubSnapshot: Equatable, Sendable {
    public let pointIndex: Int
    public let timeMs: Int64
    public let pressureBar: Double?
    public let waterFlowMlPerSec: Double?
    public let cupFlowGramsPerSec: Double?
    public let temperatureC: Double?
    public let waterMl: Double?
    public let yieldGrams: Double?
    public let beverageProvenance: SingleShotBeverageProvenance
    public let leverOpeningPercent: Int?
    public let xFraction: Double

    public init(
        pointIndex: Int,
        timeMs: Int64,
        pressureBar: Double?,
        waterFlowMlPerSec: Double?,
        cupFlowGramsPerSec: Double?,
        temperatureC: Double?,
        waterMl: Double?,
        yieldGrams: Double?,
        beverageProvenance: SingleShotBeverageProvenance,
        leverOpeningPercent: Int?,
        xFraction: Double
    ) {
        self.pointIndex = pointIndex
        self.timeMs = timeMs
        self.pressureBar = pressureBar
        self.waterFlowMlPerSec = waterFlowMlPerSec
        self.cupFlowGramsPerSec = cupFlowGramsPerSec
        self.temperatureC = temperatureC
        self.waterMl = waterMl
        self.yieldGrams = yieldGrams
        self.beverageProvenance = beverageProvenance
        self.leverOpeningPercent = leverOpeningPercent
        self.xFraction = xFraction
    }
}

/// Pure, zero-interpolation single-shot historical curve scrub projection.
///
/// Always snaps to an actual observed `ShotPoint` and extracts 100% raw unsmoothed values,
/// independent of display smoothing (`1€ Filter` / Gaussian / RDP). Never interpolates across
/// timestamps or `beverageSegmentId` boundaries.
public enum SingleShotScrubProjection {
    /// Snaps `rawTimeMs` to the nearest observed point in `points` and builds a raw readout snapshot.
    ///
    /// - Parameters:
    ///   - rawTimeMs: Unsnapped timeline position mapped from the user's scrub gesture.
    ///   - points: Observed shot samples (normally ordered by ascending `elapsedMs`).
    ///   - visibleMetrics: Currently active metrics for the chart.
    ///   - leverAvailable: Whether physical left-lever opening data is available for this shot.
    ///   - timeStartMs: Optional chart X-axis start bound; defaults to `points.first?.elapsedMs`.
    ///   - timeEndMs: Optional chart X-axis end bound; defaults to `points.last?.elapsedMs`.
    public static func snap(
        rawTimeMs: Int64,
        in points: [ShotPoint],
        visibleMetrics: Set<LiveChartMetric>,
        leverAvailable: Bool,
        timeStartMs: Int64? = nil,
        timeEndMs: Int64? = nil
    ) -> SingleShotScrubSnapshot? {
        guard let index = nearestPointIndex(rawTimeMs: rawTimeMs, in: points) else {
            return nil
        }
        return snapshot(
            at: index,
            in: points,
            visibleMetrics: visibleMetrics,
            leverAvailable: leverAvailable,
            timeStartMs: timeStartMs,
            timeEndMs: timeEndMs
        )
    }

    /// Builds a raw unsmoothed readout snapshot for an already-snapped `index` in `points`.
    public static func snapshot(
        at index: Int,
        in points: [ShotPoint],
        visibleMetrics: Set<LiveChartMetric>,
        leverAvailable: Bool,
        timeStartMs: Int64? = nil,
        timeEndMs: Int64? = nil
    ) -> SingleShotScrubSnapshot? {
        guard points.indices.contains(index) else { return nil }
        let point = points[index]

        let pressureBar: Double? = visibleMetrics.contains(.pressure)
            ? point.chartPressureBar
            : nil

        let waterFlowMlPerSec: Double? = visibleMetrics.contains(.waterFlow)
            ? point.chartWaterFlowMlPerSecond
            : nil

        let cupFlowGramsPerSec: Double?
        if visibleMetrics.contains(.flow), point.brewing != false {
            if let rawScaleFlow = point.scaleFlowHundredths {
                cupFlowGramsPerSec = max(0.0, Double(rawScaleFlow) / 100.0)
            } else {
                cupFlowGramsPerSec = rawCupFlowFallback(at: index, in: points)
            }
        } else {
            cupFlowGramsPerSec = nil
        }

        let temperatureC: Double? = visibleMetrics.contains(.temperature)
            ? point.displayTemperatureC
            : nil

        let waterMl: Double? = visibleMetrics.contains(.water)
            ? Double(point.waterTenthsMl) / 10.0
            : nil

        let yieldGrams: Double?
        let beverageProvenance: SingleShotBeverageProvenance
        if visibleMetrics.contains(.yield) || visibleMetrics.contains(.weight) {
            if let beverage = point.beverageHundredthsGram {
                yieldGrams = Double(beverage) / 100.0
                switch point.beverageSource {
                case .confirmed:
                    beverageProvenance = .confirmed
                case .estimated, nil:
                    beverageProvenance = .estimated
                }
            } else if let rawWeight = point.weightHundredthsGram {
                yieldGrams = Double(rawWeight) / 100.0
                beverageProvenance = .rawScaleFallback
            } else {
                yieldGrams = nil
                beverageProvenance = .none
            }
        } else {
            yieldGrams = nil
            beverageProvenance = .none
        }

        let leverOpeningPercent: Int?
        if leverAvailable,
           visibleMetrics.contains(.leverOpening),
           point.brewing != false,
           let rawLever = point.leverOpeningPercent,
           (0...100).contains(rawLever)
        {
            leverOpeningPercent = rawLever
        } else {
            leverOpeningPercent = nil
        }

        let resolvedStart = timeStartMs ?? points.first?.elapsedMs ?? 0
        let resolvedEnd = timeEndMs ?? points.last?.elapsedMs ?? resolvedStart
        let xFraction: Double
        if resolvedEnd > resolvedStart {
            let rawFraction = Double(point.elapsedMs - resolvedStart) / Double(resolvedEnd - resolvedStart)
            xFraction = min(max(rawFraction, 0.0), 1.0)
        } else {
            xFraction = 0.0
        }

        return SingleShotScrubSnapshot(
            pointIndex: index,
            timeMs: point.elapsedMs,
            pressureBar: pressureBar,
            waterFlowMlPerSec: waterFlowMlPerSec,
            cupFlowGramsPerSec: cupFlowGramsPerSec,
            temperatureC: temperatureC,
            waterMl: waterMl,
            yieldGrams: yieldGrams,
            beverageProvenance: beverageProvenance,
            leverOpeningPercent: leverOpeningPercent,
            xFraction: xFraction
        )
    }

    /// Computes a floating tooltip card's leading X origin clamped within `[plotLeft, plotRight]`.
    ///
    /// Flips cleanly between right of the crosshair (left half of plot) and left of the crosshair
    /// (right half of plot), falling back safely when space on the preferred side is tight.
    public static func tooltipFrameOriginX(
        crosshairX: Double,
        plotLeft: Double,
        plotRight: Double,
        cardWidth: Double,
        gap: Double = 10.0
    ) -> Double {
        let minLeft = min(plotLeft, plotRight)
        let maxRight = max(plotLeft, plotRight)
        let plotWidth = max(maxRight - minLeft, 0.0)
        let safeCardWidth = max(cardWidth, 0.0)
        let safeGap = max(gap, 0.0)

        if safeCardWidth >= plotWidth {
            return minLeft
        }

        let maxOriginX = maxRight - safeCardWidth
        let rightCandidate = crosshairX + safeGap
        let leftCandidate = crosshairX - safeGap - safeCardWidth
        let preferRight = crosshairX < (minLeft + maxRight) / 2.0

        let chosen: Double
        if preferRight && rightCandidate + safeCardWidth <= maxRight {
            chosen = rightCandidate
        } else if !preferRight && leftCandidate >= minLeft {
            chosen = leftCandidate
        } else if rightCandidate + safeCardWidth <= maxRight {
            chosen = rightCandidate
        } else if leftCandidate >= minLeft {
            chosen = leftCandidate
        } else {
            chosen = preferRight ? maxOriginX : minLeft
        }
        return min(max(chosen, minLeft), maxOriginX)
    }

    // MARK: - Private Helpers

    private static func nearestPointIndex(rawTimeMs: Int64, in points: [ShotPoint]) -> Int? {
        guard !points.isEmpty else { return nil }
        if isNonDecreasing(points) {
            return ChartScrubMath.nearestIndex(in: points, targetMs: rawTimeMs)
        }
        let clamped = max(rawTimeMs, 0)
        var bestIndex = 0
        var bestDiff = Int64.max
        for idx in points.indices {
            let diff = abs(points[idx].elapsedMs - clamped)
            if diff < bestDiff {
                bestDiff = diff
                bestIndex = idx
            }
        }
        return bestIndex
    }

    private static func isNonDecreasing(_ points: [ShotPoint]) -> Bool {
        for idx in points.indices.dropFirst() where points[idx].elapsedMs < points[idx - 1].elapsedMs {
            return false
        }
        return true
    }

    /// Raw unsmoothed `CupFlowProjection` fallback used ONLY when `scaleFlowHundredths == nil`.
    /// Scopes the rolling derivative strictly inside the contiguous same-`beverageSegmentId` run
    /// so cup flow never crosses a `beverageSegmentId` boundary.
    private static func rawCupFlowFallback(at index: Int, in points: [ShotPoint]) -> Double? {
        let targetSegmentId = points[index].beverageSegmentId
        var start = index
        if let targetSegmentId {
            while start > 0 && points[start - 1].beverageSegmentId == targetSegmentId {
                start -= 1
            }
        } else {
            start = 0
        }
        let slice = Array(points[start...index])
        return CupFlowProjection.values(slice).last ?? nil
    }
}
