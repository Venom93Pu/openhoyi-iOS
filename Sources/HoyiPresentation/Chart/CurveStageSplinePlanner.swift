import Foundation
import HoyiProtocol

/// Normalized stage plateau descriptor shared across factory and custom curves.
public struct CurveStageSegment: Equatable, Sendable {
    public let startX: Double
    public let endX: Double
    public let normalizedY: Double
    public let isFlow: Bool

    public init(startX: Double, endX: Double, normalizedY: Double, isFlow: Bool) {
        self.startX = startX
        self.endX = endX
        self.normalizedY = normalizedY
        self.isFlow = isFlow
    }
}

/// Contiguous same-mode (`pressure` or `flow`) stage run planned into Fritsch–Carlson monotone cubics.
public struct CurveModeRun: Equatable, Sendable {
    public let isFlow: Bool
    public let cubics: [MonotoneCubicSegment]

    public init(isFlow: Bool, cubics: [MonotoneCubicSegment]) {
        self.isFlow = isFlow
        self.cubics = cubics
    }
}

/// Smooth C¹ horizontal-tangent S-curve bridge connecting adjacent runs of opposite control modes
/// (`pressure ↔ flow`), paired with its exact cubic midpoint (`t = 0.5`) handoff coordinate.
public struct CurveModeBridge: Equatable, Sendable {
    public let fromIsFlow: Bool
    public let toIsFlow: Bool
    public let segment: MonotoneCubicSegment
    public let handoffPoint: MonotoneCubicPoint

    public init(
        fromIsFlow: Bool,
        toIsFlow: Bool,
        segment: MonotoneCubicSegment,
        handoffPoint: MonotoneCubicPoint
    ) {
        self.fromIsFlow = fromIsFlow
        self.toIsFlow = toIsFlow
        self.segment = segment
        self.handoffPoint = handoffPoint
    }
}

/// Complete spline rendering plan for a single-mode or hybrid (`bar` + `ml/s`) curve.
public struct CurveStageSplinePlan: Equatable, Sendable {
    public let runs: [CurveModeRun]
    public let bridges: [CurveModeBridge]
    public let hasPressure: Bool
    public let hasFlow: Bool

    public var isHybrid: Bool { hasPressure && hasFlow }

    public init(
        runs: [CurveModeRun],
        bridges: [CurveModeBridge],
        hasPressure: Bool,
        hasFlow: Bool
    ) {
        self.runs = runs
        self.bridges = bridges
        self.hasPressure = hasPressure
        self.hasFlow = hasFlow
    }
}

/// Pure geometry planner converting factory or custom curve stages into smooth Fritsch–Carlson
/// monotone cubic runs plus C¹ gradient S-curve bridges across pressure↔flow mode switches.
public enum CurveStageSplinePlanner {
    private static let internalTransitionInsetCap = 0.055
    private static let internalTransitionInsetRatio = 0.25
    private static let modeBridgeInsetCap = 0.032
    private static let modeBridgeInsetRatio = 0.18
    private static let minSpanEpsilon = 1e-9

    public static func plan(
        stages: [CurveStageSegment],
        plotMinX: Double,
        plotWidth: Double,
        plotMinY: Double,
        plotHeight: Double
    ) -> CurveStageSplinePlan {
        guard plotMinX.isFinite,
              plotWidth.isFinite,
              plotMinY.isFinite,
              plotHeight.isFinite,
              plotWidth > 0,
              plotHeight > 0
        else {
            return CurveStageSplinePlan(runs: [], bridges: [], hasPressure: false, hasFlow: false)
        }

        let sanitized: [CurveStageSegment] = stages.compactMap { stage in
            guard stage.startX.isFinite,
                  stage.endX.isFinite,
                  stage.normalizedY.isFinite
            else {
                return nil
            }
            let clampedStart = min(max(stage.startX, 0.0), 1.0)
            let clampedEnd = min(max(stage.endX, 0.0), 1.0)
            guard clampedEnd - clampedStart > minSpanEpsilon else {
                return nil
            }
            let clampedY = min(max(stage.normalizedY, 0.0), 1.0)
            return CurveStageSegment(
                startX: clampedStart,
                endX: clampedEnd,
                normalizedY: clampedY,
                isFlow: stage.isFlow
            )
        }

        guard !sanitized.isEmpty else {
            return CurveStageSplinePlan(runs: [], bridges: [], hasPressure: false, hasFlow: false)
        }

        var groupedRuns: [(isFlow: Bool, stages: [CurveStageSegment])] = []
        groupedRuns.reserveCapacity(sanitized.count)
        for stage in sanitized {
            if let last = groupedRuns.last, last.isFlow == stage.isFlow {
                groupedRuns[groupedRuns.count - 1].stages.append(stage)
            } else {
                groupedRuns.append((isFlow: stage.isFlow, stages: [stage]))
            }
        }

        let plotMaxY = plotMinY + plotHeight
        var runs: [CurveModeRun] = []
        runs.reserveCapacity(groupedRuns.count)

        for (runIndex, run) in groupedRuns.enumerated() {
            let hasPreviousRun = runIndex > 0
            let hasNextRun = runIndex + 1 < groupedRuns.count
            var anchors: [MonotoneCubicPoint] = []
            anchors.reserveCapacity(run.stages.count * 2)

            for (stageOffset, stage) in run.stages.enumerated() {
                let span = max(0.0, stage.endX - stage.startX)
                let isFirstInRun = stageOffset == 0
                let isLastInRun = stageOffset + 1 == run.stages.count

                let leftInset: Double
                if !isFirstInRun {
                    leftInset = min(internalTransitionInsetCap, span * internalTransitionInsetRatio)
                } else if hasPreviousRun {
                    leftInset = min(modeBridgeInsetCap, span * modeBridgeInsetRatio)
                } else {
                    leftInset = 0.0
                }

                let rightInset: Double
                if !isLastInRun {
                    rightInset = min(internalTransitionInsetCap, span * internalTransitionInsetRatio)
                } else if hasNextRun {
                    rightInset = min(modeBridgeInsetCap, span * modeBridgeInsetRatio)
                } else {
                    rightInset = 0.0
                }

                let x0 = stage.startX + leftInset
                let x1 = stage.endX - rightInset
                let py = plotMaxY - stage.normalizedY * plotHeight

                if x1 > x0 + 1e-6 {
                    anchors.append(MonotoneCubicPoint(x: plotMinX + x0 * plotWidth, y: py))
                    anchors.append(MonotoneCubicPoint(x: plotMinX + x1 * plotWidth, y: py))
                } else if run.stages.count == 1, stage.endX > stage.startX + minSpanEpsilon {
                    anchors.append(MonotoneCubicPoint(x: plotMinX + stage.startX * plotWidth, y: py))
                    anchors.append(MonotoneCubicPoint(x: plotMinX + stage.endX * plotWidth, y: py))
                } else {
                    let midX = (stage.startX + stage.endX) * 0.5
                    anchors.append(MonotoneCubicPoint(x: plotMinX + midX * plotWidth, y: py))
                }
            }

            let cubics = MonotoneCubicSpline.cubics(points: anchors)
            guard !cubics.isEmpty else { continue }
            runs.append(CurveModeRun(isFlow: run.isFlow, cubics: cubics))
        }

        var bridges: [CurveModeBridge] = []
        if runs.count >= 2 {
            bridges.reserveCapacity(runs.count - 1)
            for idx in 0..<(runs.count - 1) {
                let prev = runs[idx]
                let next = runs[idx + 1]
                guard prev.isFlow != next.isFlow,
                      let start = prev.cubics.last?.end,
                      let end = next.cubics.first?.start
                else {
                    continue
                }
                let midX = (start.x + end.x) * 0.5
                let control1 = MonotoneCubicPoint(x: midX, y: start.y)
                let control2 = MonotoneCubicPoint(x: midX, y: end.y)
                let segment = MonotoneCubicSegment(
                    start: start,
                    control1: control1,
                    control2: control2,
                    end: end
                )
                let handoffPoint = MonotoneCubicPoint(
                    x: midX,
                    y: (start.y + end.y) * 0.5
                )
                bridges.append(CurveModeBridge(
                    fromIsFlow: prev.isFlow,
                    toIsFlow: next.isFlow,
                    segment: segment,
                    handoffPoint: handoffPoint
                ))
            }
        }

        let hasPressure = runs.contains { !$0.isFlow }
        let hasFlow = runs.contains { $0.isFlow }
        return CurveStageSplinePlan(
            runs: runs,
            bridges: bridges,
            hasPressure: hasPressure,
            hasFlow: hasFlow
        )
    }

    /// Converts `FactoryCurveSparklinePlanner.points(for:)` output into normalized stage segments.
    public static func stages(from points: [CurveSparklinePoint]) -> [CurveStageSegment] {
        guard !points.isEmpty else { return [] }
        let grouped = Dictionary(grouping: points, by: \.stageIndex)
        return grouped.keys
            .sorted()
            .compactMap { stageIndex in
                guard let seg = grouped[stageIndex],
                      let first = seg.first,
                      let minX = seg.map(\.x).min(),
                      let maxX = seg.map(\.x).max()
                else {
                    return nil
                }
                return CurveStageSegment(
                    startX: minX,
                    endX: maxX,
                    normalizedY: first.y,
                    isFlow: first.isFlow
                )
            }
    }

    /// Converts any `CustomCurveDocument` (schema 1/2/3, pressure, flow, flow-raw, or hybrid)
    /// into normalized stage segments matching `FactoryCurveSparklinePlanner` proportions.
    public static func stages(from document: CustomCurveDocument) -> [CurveStageSegment] {
        let docStages = document.stages
        guard !docStages.isEmpty else { return [] }

        let weights: [Double] = docStages.enumerated().map { idx, stage in
            let waterMl = Double(stage.waterTenthsMl) / 10.0
            if waterMl > 0 { return waterMl }
            if idx == 0, let dur = document.configuration?.firstDurationSeconds, dur > 0 {
                return Double(dur)
            }
            return 10.0
        }
        let totalWeight = max(weights.reduce(0, +), 1.0)
        var cursor = 0.0

        return docStages.enumerated().map { idx, stage in
            let isFlow = document.controlMode == .flowRaw || document.isFlowStage(index: idx)
            let maxScale: Double = isFlow ? 100.0 : 120.0
            let normalizedY = min(max(Double(stage.target) / maxScale, 0.0), 1.0)
            let startX = cursor / totalWeight
            cursor += weights[idx]
            let endX = cursor / totalWeight
            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: isFlow
            )
        }
    }

    /// Maps a normalized horizontal position (`0...1` across `plotRect`) to the original 0-based
    /// stage index in `stages`, using the exact same sanitization boundaries as `plan(...)`.
    public static func stageIndex(
        atNormalizedX normalizedX: Double,
        in stages: [CurveStageSegment]
    ) -> Int? {
        guard normalizedX.isFinite, !stages.isEmpty else { return nil }
        let clampedX = min(max(normalizedX, 0.0), 1.0)

        let indexedValid: [(index: Int, startX: Double, endX: Double)] = stages.enumerated().compactMap { index, stage in
            guard stage.startX.isFinite, stage.endX.isFinite, stage.normalizedY.isFinite else {
                return nil
            }
            let start = min(max(stage.startX, 0.0), 1.0)
            let end = min(max(stage.endX, 0.0), 1.0)
            guard end - start > minSpanEpsilon else { return nil }
            return (index: index, startX: start, endX: end)
        }

        guard !indexedValid.isEmpty else { return nil }

        for (offset, item) in indexedValid.enumerated() {
            let isLast = offset + 1 == indexedValid.count
            if clampedX >= item.startX && (isLast ? clampedX <= item.endX : clampedX < item.endX) {
                return item.index
            }
        }

        return indexedValid.min { lhs, rhs in
            let lhsDist = min(abs(clampedX - lhs.startX), abs(clampedX - lhs.endX))
            let rhsDist = min(abs(clampedX - rhs.startX), abs(clampedX - rhs.endX))
            return lhsDist < rhsDist
        }?.index
    }
}
