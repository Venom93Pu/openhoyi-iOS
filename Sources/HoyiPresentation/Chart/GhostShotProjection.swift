import Foundation
import HoyiData

/// Metadata candidate evaluated when selecting or auto-recommending a Ghost reference shot.
public struct GhostShotCandidate: Equatable, Identifiable, Sendable {
    public let shotId: String
    public let curveId: String
    public let curveName: String
    public let beanId: String?
    public let beanName: String?
    public let startedAtMs: Int64
    public let elapsedMs: Int64?
    public let rating: Int?
    public let status: ShotStatus
    public let hasSamples: Bool

    public var id: String { shotId }

    public init(
        shotId: String,
        curveId: String,
        curveName: String,
        beanId: String? = nil,
        beanName: String? = nil,
        startedAtMs: Int64,
        elapsedMs: Int64? = nil,
        rating: Int? = nil,
        status: ShotStatus = .ended,
        hasSamples: Bool = true
    ) {
        self.shotId = shotId
        self.curveId = curveId
        self.curveName = curveName
        self.beanId = beanId
        self.beanName = beanName
        self.startedAtMs = startedAtMs
        self.elapsedMs = elapsedMs
        self.rating = rating
        self.status = status
        self.hasSamples = hasSamples
    }
}

/// Resolution tier explaining why a specific historical shot was selected as the live Ghost reference.
public enum GhostShotMatchTier: String, Equatable, Sendable {
    case pinned
    case beanAndCurveRating5
    case curveRating5
    case beanRating5
    case latestRating5
}

/// Resolved Ghost reference shot candidate plus provenance (`isPinned` & `matchTier`).
public struct GhostShotSelectionResult: Equatable, Sendable {
    public let candidate: GhostShotCandidate
    public let isPinned: Bool
    public let matchTier: GhostShotMatchTier

    public init(
        candidate: GhostShotCandidate,
        isPinned: Bool,
        matchTier: GhostShotMatchTier
    ) {
        self.candidate = candidate
        self.isPinned = isPinned
        self.matchTier = matchTier
    }
}

/// Semi-transparent dashed Ghost reference track aligned by `elapsedMs` for live extraction overlays.
///
/// Strictly display-only: never mutates persisted telemetry, never sends BLE commands,
/// and never interpolates across `beverageSegmentId` boundaries or fabricates missing scale yield.
public struct GhostShotTrack: Equatable, Sendable {
    public static let supportedMetrics: [LiveChartMetric] = [
        .pressure,
        .waterFlow,
        .flow,
        .yield,
    ]

    public let shotId: String
    public let title: String
    public let subtitle: String?
    public let isPinned: Bool
    public let matchTier: GhostShotMatchTier
    public let durationMs: Int64
    public let seriesByMetric: [LiveChartMetric: [[ChartValue]]]

    public var durationSeconds: Double {
        Double(durationMs) / 1_000.0
    }

    public var isEmpty: Bool {
        seriesByMetric.values.allSatisfy { segments in
            segments.allSatisfy(\.isEmpty)
        }
    }

    public init(
        shotId: String,
        title: String,
        subtitle: String? = nil,
        isPinned: Bool,
        matchTier: GhostShotMatchTier,
        durationMs: Int64,
        seriesByMetric: [LiveChartMetric: [[ChartValue]]]
    ) {
        self.shotId = shotId
        self.title = title
        self.subtitle = subtitle
        self.isPinned = isPinned
        self.matchTier = matchTier
        self.durationMs = max(0, durationMs)
        self.seriesByMetric = seriesByMetric
    }

    public func segments(for metric: LiveChartMetric) -> [[ChartValue]] {
        seriesByMetric[metric] ?? []
    }
}

/// Pure-function Ghost reference shot selector & `elapsedSeconds`-aligned track projector.
public enum GhostShotProjection {
    public static let ghostStrokeOpacity: Double = 0.38
    public static let ghostDashPattern: [Double] = [6.0, 4.0]
    public static let ghostLineWidth: Double = 1.6

    /// Resolves the active Ghost reference shot:
    /// 1) Explicit user-pinned `pinnedShotId` (when valid, non-`.notStarted`, and has stored samples).
    /// 2) Otherwise auto-recommends the most recent `rating == 5` completed shot matching the active
    ///    default bean + active curve (narrowing strictly to non-nil constraints without cross-bean contamination).
    public static func recommend(
        candidates: [GhostShotCandidate],
        activeCurveId: String?,
        defaultBeanId: String?,
        pinnedShotId: String?
    ) -> GhostShotSelectionResult? {
        let validCandidates = candidates.filter { $0.status != .notStarted && $0.hasSamples }
        guard !validCandidates.isEmpty else { return nil }

        // 1. Explicit pin takes strict precedence.
        if let pinnedShotId = normalizedId(pinnedShotId),
           let pinned = validCandidates.first(where: { $0.shotId == pinnedShotId })
        {
            return GhostShotSelectionResult(
                candidate: pinned,
                isPinned: true,
                matchTier: .pinned
            )
        }

        // 2. Auto-recommend most recent rating == 5 completed shot matching active bean & curve.
        let fiveStarEnded = validCandidates
            .filter { $0.status == .ended && $0.rating == 5 }
            .sorted { lhs, rhs in
                if lhs.startedAtMs != rhs.startedAtMs {
                    return lhs.startedAtMs > rhs.startedAtMs
                }
                return lhs.shotId > rhs.shotId
            }

        guard !fiveStarEnded.isEmpty else { return nil }

        let targetCurve = normalizedId(activeCurveId)
        let targetBean = normalizedId(defaultBeanId)

        if let targetBean, let targetCurve {
            guard let exact = fiveStarEnded.first(where: {
                normalizedId($0.beanId) == targetBean && normalizedId($0.curveId) == targetCurve
            }) else {
                return nil
            }
            return GhostShotSelectionResult(
                candidate: exact,
                isPinned: false,
                matchTier: .beanAndCurveRating5
            )
        }

        if let targetCurve {
            guard let matched = fiveStarEnded.first(where: { normalizedId($0.curveId) == targetCurve }) else {
                return nil
            }
            return GhostShotSelectionResult(
                candidate: matched,
                isPinned: false,
                matchTier: .curveRating5
            )
        }

        if let targetBean {
            guard let matched = fiveStarEnded.first(where: { normalizedId($0.beanId) == targetBean }) else {
                return nil
            }
            return GhostShotSelectionResult(
                candidate: matched,
                isPinned: false,
                matchTier: .beanRating5
            )
        }

        return GhostShotSelectionResult(
            candidate: fiveStarEnded[0],
            isPinned: false,
            matchTier: .latestRating5
        )
    }

    /// Projects a historical shot's raw `ShotPoint` samples into a smooth, dashed Ghost overlay track
    /// aligned by `elapsedMs` (`elapsedSeconds`).
    ///
    /// - Pressure & machine water flow come from `0x80` telemetry.
    /// - Cup flow (`.flow`) and net beverage yield (`.yield`) are projected strictly from confirmed/estimated
    ///   net beverage weight / scale flow; missing scale data stays empty and `.yield` NEVER bridges across
    ///   `beverageSegmentId` boundaries.
    public static func project(
        shotId: String,
        title: String,
        subtitle: String? = nil,
        isPinned: Bool,
        matchTier: GhostShotMatchTier = .pinned,
        points: [ShotPoint],
        smoothingPolicy: any ChartDisplaySmoothingPolicy = OneEuroChartDisplaySmoother()
    ) -> GhostShotTrack {
        let sorted = normalizePoints(points)
        guard !sorted.isEmpty else {
            return GhostShotTrack(
                shotId: shotId,
                title: title,
                subtitle: subtitle,
                isPinned: isPinned,
                matchTier: matchTier,
                durationMs: 0,
                seriesByMetric: [:]
            )
        }

        let maxGapMs = LiveChartProjection.maxGapMs
        var seriesByMetric: [LiveChartMetric: [[ChartValue]]] = [:]

        // Pressure (bar)
        let rawPressure = extractSegments(points: sorted, metric: .pressure, maxGapMs: maxGapMs)
        if !rawPressure.isEmpty {
            seriesByMetric[.pressure] = rawPressure.map {
                smoothingPolicy.smoothStaticSegment($0, metric: .pressure, decimate: true)
            }
        }

        // Machine water flow (mL/s)
        let rawWaterFlow = extractSegments(points: sorted, metric: .waterFlow, maxGapMs: maxGapMs)
        if !rawWaterFlow.isEmpty {
            seriesByMetric[.waterFlow] = rawWaterFlow.map {
                smoothingPolicy.smoothStaticSegment($0, metric: .waterFlow, decimate: true)
            }
        }

        // Cup flow (g/s) — only when scale data is present
        let cupFlowValues = smoothingPolicy.liveCupFlow(sorted)
        let rawCupFlow = segmentsFromDerivedValues(points: sorted, values: cupFlowValues, maxGapMs: maxGapMs)
        if !rawCupFlow.isEmpty {
            seriesByMetric[.flow] = rawCupFlow.map {
                smoothingPolicy.smoothStaticSegment($0, metric: .flow, decimate: true)
            }
        }

        // Net beverage yield (g) — strictly segmented by `beverageSegmentId`, never forged without sidecar
        let rawYield = extractSegments(points: sorted, metric: .yield, maxGapMs: maxGapMs)
        if !rawYield.isEmpty {
            seriesByMetric[.yield] = rawYield.map {
                smoothingPolicy.smoothStaticSegment($0, metric: .yield, decimate: true)
            }
        }

        return GhostShotTrack(
            shotId: shotId,
            title: title,
            subtitle: subtitle,
            isPinned: isPinned,
            matchTier: matchTier,
            durationMs: sorted.last?.elapsedMs ?? 0,
            seriesByMetric: seriesByMetric
        )
    }

    // MARK: - Internal Helpers

    private static func normalizedId(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func normalizePoints(_ points: [ShotPoint]) -> [ShotPoint] {
        var strictlyOrdered = true
        for i in points.indices {
            if points[i].elapsedMs < 0 {
                strictlyOrdered = false
                break
            }
            if i > 0 && points[i].elapsedMs <= points[i - 1].elapsedMs {
                strictlyOrdered = false
                break
            }
        }
        if strictlyOrdered {
            return points
        }
        var dedup: [ShotPoint] = []
        dedup.reserveCapacity(points.count)
        for p in points.sorted(by: { $0.elapsedMs < $1.elapsedMs }) where p.elapsedMs >= 0 {
            if let last = dedup.last, last.elapsedMs == p.elapsedMs {
                dedup[dedup.count - 1] = p
            } else {
                dedup.append(p)
            }
        }
        return dedup
    }

    private static func extractSegments(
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
            case .waterFlow:
                value = point.chartWaterFlowMlPerSecond
            case .yield:
                // Strictly require net beverage weight sidecar; never forge from raw uncalibrated weight.
                if let beverage = point.beverageHundredthsGram, point.beverageSource != nil {
                    value = Double(beverage) / 100.0
                } else {
                    value = nil
                }
            default:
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
                let brokeYieldSegment = metric == .yield && point.beverageSegmentId != prior.beverageSegmentId
                if brokeGap || brokeYieldSegment {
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

    private static func segmentsFromDerivedValues(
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
}
