import Foundation
import HoyiData
import HoyiProtocol

/// Rendering style classification shared across traditional curves and Schema 4 advanced curves.
/// - `.pressureConstant`: solid pressure curve (left axis, 0...12 bar)
/// - `.pressureFollow`: dashed follow-pressure curve (left axis, 0...12 bar)
/// - `.flow`: solid flow curve (right axis on hybrid curves or primary axis on flow-only curves, 0...10 mL/s)
/// - `.bloom`: dashed zero-flow soak baseline along `normalizedY == 0`
public enum CurveStageVisualKind: String, Equatable, Hashable, Sendable {
    case pressureConstant
    case pressureFollow
    case flow
    case bloom

    public var isPressure: Bool {
        self == .pressureConstant || self == .pressureFollow
    }

    public var isFlow: Bool {
        self == .flow
    }

    public var isBloom: Bool {
        self == .bloom
    }

    public var isDashed: Bool {
        self == .pressureFollow || self == .bloom
    }
}

/// Weight / time / water cut annotation attached to an advanced curve stage.
public struct CurveStageExitAnnotation: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case weight
        case time
        case water
    }

    public let stageIndex: Int
    public let stageNumber: Int
    public let stageName: String
    public let kind: Kind
    /// Raw exit value: hundredths of gram for `.weight`, seconds for `.time`, tenths of mL for `.water`.
    public let rawValue: Int
    public let isFinalStage: Bool

    public init(
        stageIndex: Int,
        stageNumber: Int,
        stageName: String,
        kind: Kind,
        rawValue: Int,
        isFinalStage: Bool
    ) {
        self.stageIndex = stageIndex
        self.stageNumber = stageNumber
        self.stageName = stageName
        self.kind = kind
        self.rawValue = rawValue
        self.isFinalStage = isFinalStage
    }

    /// Short unit badge suitable for tight stage boundary labels (e.g. `25g`, `1.5g`, `18s`, `20mL`).
    public var compactLabel: String {
        switch kind {
        case .weight:
            return "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: rawValue))g"
        case .time:
            return "\(rawValue)s"
        case .water:
            return "\(CurveLibraryFilterPolicy.formatTenthsCompact(rawValue))mL"
        }
    }

    /// Full human-friendly localized exit condition text.
    public func localizedLabel(language: AppLanguage) -> String {
        switch kind {
        case .weight:
            let grams = CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: rawValue)
            return HoyiV010Strings.format(
                isFinalStage ? "curve_stage_stop_weight" : "curve_stage_cut_weight",
                language: language,
                grams
            )
        case .time:
            return HoyiV010Strings.format("curve_stage_cut_time", language: language, rawValue)
        case .water:
            let ml = CurveLibraryFilterPolicy.formatTenthsCompact(rawValue)
            return HoyiV010Strings.format(
                isFinalStage ? "curve_stage_stop_water" : "curve_stage_cut_water",
                language: language,
                ml
            )
        }
    }
}

/// Normalized stage plateau descriptor shared across factory, custom (Schema 1–3),
/// and advanced (Schema 4, 1–20 stages) curves.
public struct CurveStageSegment: Equatable, Sendable {
    public let startX: Double
    public let endX: Double
    public let normalizedY: Double
    public let isFlow: Bool
    public let visualKind: CurveStageVisualKind
    public let exitAnnotation: CurveStageExitAnnotation?

    public init(
        startX: Double,
        endX: Double,
        normalizedY: Double,
        isFlow: Bool,
        visualKind: CurveStageVisualKind? = nil,
        exitAnnotation: CurveStageExitAnnotation? = nil
    ) {
        self.startX = startX
        self.endX = endX
        self.normalizedY = normalizedY
        self.isFlow = isFlow
        self.visualKind = visualKind ?? (isFlow ? .flow : .pressureConstant)
        self.exitAnnotation = exitAnnotation
    }
}

/// Contiguous same-visual-mode stage run planned into Fritsch–Carlson monotone cubics.
public struct CurveModeRun: Equatable, Sendable {
    public let isFlow: Bool
    public let visualKind: CurveStageVisualKind
    public let cubics: [MonotoneCubicSegment]

    public init(
        isFlow: Bool,
        visualKind: CurveStageVisualKind? = nil,
        cubics: [MonotoneCubicSegment]
    ) {
        self.isFlow = isFlow
        self.visualKind = visualKind ?? (isFlow ? .flow : .pressureConstant)
        self.cubics = cubics
    }
}

/// Smooth C¹ horizontal-tangent S-curve bridge connecting adjacent runs of distinct visual modes
/// (`pressureConstant ↔ pressureFollow ↔ flow ↔ bloom`), paired with its exact cubic midpoint (`t = 0.5`).
public struct CurveModeBridge: Equatable, Sendable {
    public let fromIsFlow: Bool
    public let toIsFlow: Bool
    public let fromVisualKind: CurveStageVisualKind
    public let toVisualKind: CurveStageVisualKind
    public let segment: MonotoneCubicSegment
    public let handoffPoint: MonotoneCubicPoint

    public init(
        fromIsFlow: Bool,
        toIsFlow: Bool,
        fromVisualKind: CurveStageVisualKind? = nil,
        toVisualKind: CurveStageVisualKind? = nil,
        segment: MonotoneCubicSegment,
        handoffPoint: MonotoneCubicPoint
    ) {
        self.fromIsFlow = fromIsFlow
        self.toIsFlow = toIsFlow
        self.fromVisualKind = fromVisualKind ?? (fromIsFlow ? .flow : .pressureConstant)
        self.toVisualKind = toVisualKind ?? (toIsFlow ? .flow : .pressureConstant)
        self.segment = segment
        self.handoffPoint = handoffPoint
    }
}

/// Resolved plot-space coordinates for a single stage plateau and its cut annotation.
public struct CurveStageBoundaryAnnotation: Equatable, Sendable {
    public let stageIndex: Int
    public let startX: Double
    public let endX: Double
    public let midX: Double
    public let y: Double
    public let visualKind: CurveStageVisualKind
    public let exitAnnotation: CurveStageExitAnnotation?

    public init(
        stageIndex: Int,
        startX: Double,
        endX: Double,
        midX: Double,
        y: Double,
        visualKind: CurveStageVisualKind,
        exitAnnotation: CurveStageExitAnnotation?
    ) {
        self.stageIndex = stageIndex
        self.startX = startX
        self.endX = endX
        self.midX = midX
        self.y = y
        self.visualKind = visualKind
        self.exitAnnotation = exitAnnotation
    }
}

/// Complete spline rendering plan for any traditional or Schema 4 advanced curve.
public struct CurveStageSplinePlan: Equatable, Sendable {
    public let runs: [CurveModeRun]
    public let bridges: [CurveModeBridge]
    public let hasPressure: Bool
    public let hasFlow: Bool
    public let hasBloom: Bool
    public let stageBoundaries: [CurveStageBoundaryAnnotation]

    public var isHybrid: Bool { hasPressure && hasFlow }

    public init(
        runs: [CurveModeRun],
        bridges: [CurveModeBridge],
        hasPressure: Bool,
        hasFlow: Bool,
        hasBloom: Bool = false,
        stageBoundaries: [CurveStageBoundaryAnnotation] = []
    ) {
        self.runs = runs
        self.bridges = bridges
        self.hasPressure = hasPressure
        self.hasFlow = hasFlow
        self.hasBloom = hasBloom
        self.stageBoundaries = stageBoundaries
    }
}

/// Pure geometry planner converting factory, custom (Schema 1–3), or advanced (Schema 4, 1–20 stages)
/// curves into smooth Fritsch–Carlson monotone cubic runs plus C¹ gradient S-curve bridges across
/// pressure/follow/flow/bloom mode switches.
public enum CurveStageSplinePlanner {
    private static let internalTransitionInsetCap = 0.055
    private static let internalTransitionInsetRatio = 0.25
    private static let modeBridgeInsetCap = 0.032
    private static let modeBridgeInsetRatio = 0.18
    private static let minSpanEpsilon = 1e-9
    private static let minAdvancedStageWidthWeight = 6.0
    private static let maxAdvancedStageWidthWeight = 36.0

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

        let sanitized: [(originalIndex: Int, segment: CurveStageSegment)] = stages.enumerated().compactMap { index, stage in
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
            let clampedY = stage.visualKind.isBloom ? 0.0 : min(max(stage.normalizedY, 0.0), 1.0)
            let normalized = CurveStageSegment(
                startX: clampedStart,
                endX: clampedEnd,
                normalizedY: clampedY,
                isFlow: stage.visualKind.isFlow,
                visualKind: stage.visualKind,
                exitAnnotation: stage.exitAnnotation
            )
            return (originalIndex: index, segment: normalized)
        }

        guard !sanitized.isEmpty else {
            return CurveStageSplinePlan(runs: [], bridges: [], hasPressure: false, hasFlow: false)
        }

        var groupedRuns: [(visualKind: CurveStageVisualKind, stages: [CurveStageSegment])] = []
        groupedRuns.reserveCapacity(sanitized.count)
        for item in sanitized {
            let stage = item.segment
            if let last = groupedRuns.last, last.visualKind == stage.visualKind {
                groupedRuns[groupedRuns.count - 1].stages.append(stage)
            } else {
                groupedRuns.append((visualKind: stage.visualKind, stages: [stage]))
            }
        }

        let plotMaxY = plotMinY + plotHeight
        let stageBoundaries: [CurveStageBoundaryAnnotation] = sanitized.map { item in
            let seg = item.segment
            let sx = plotMinX + seg.startX * plotWidth
            let ex = plotMinX + seg.endX * plotWidth
            let py = plotMaxY - seg.normalizedY * plotHeight
            return CurveStageBoundaryAnnotation(
                stageIndex: item.originalIndex,
                startX: sx,
                endX: ex,
                midX: (sx + ex) * 0.5,
                y: py,
                visualKind: seg.visualKind,
                exitAnnotation: seg.exitAnnotation
            )
        }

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
            runs.append(
                CurveModeRun(
                    isFlow: run.visualKind.isFlow,
                    visualKind: run.visualKind,
                    cubics: cubics
                )
            )
        }

        var bridges: [CurveModeBridge] = []
        if runs.count >= 2 {
            bridges.reserveCapacity(runs.count - 1)
            for idx in 0..<(runs.count - 1) {
                let prev = runs[idx]
                let next = runs[idx + 1]
                guard prev.visualKind != next.visualKind,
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
                    fromVisualKind: prev.visualKind,
                    toVisualKind: next.visualKind,
                    segment: segment,
                    handoffPoint: handoffPoint
                ))
            }
        }

        let hasPressure = runs.contains { $0.visualKind.isPressure }
        let hasFlow = runs.contains { $0.visualKind.isFlow }
        let hasBloom = runs.contains { $0.visualKind.isBloom }
        return CurveStageSplinePlan(
            runs: runs,
            bridges: bridges,
            hasPressure: hasPressure,
            hasFlow: hasFlow,
            hasBloom: hasBloom,
            stageBoundaries: stageBoundaries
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

    /// Converts a Schema 4 `AdvancedCurveProfile` (1–20 stages across pressure constant,
    /// pressure follow, flow, and zero-flow bloom) into normalized stage segments with
    /// weight/time/water cut annotations for the unified monotone spline renderer.
    public static func stages(from profile: AdvancedCurveProfile) -> [CurveStageSegment] {
        let profileStages = profile.stages
        guard !profileStages.isEmpty else { return [] }

        let weights: [Double] = profileStages.enumerated().map { idx, stage in
            let raw: Double
            switch stage.exitType {
            case .weight:
                let prev = profile.previousWeightExitBefore(idx)
                raw = Double(max(stage.exitValue - prev, 100)) / 100.0
            case .time:
                raw = Double(max(stage.exitValue, 1)) * 0.9
            case .water:
                raw = Double(max(stage.exitValue, 10)) / 10.0 * 0.5
            }
            return min(max(raw, minAdvancedStageWidthWeight), maxAdvancedStageWidthWeight)
        }
        let totalWeight = max(weights.reduce(0, +), 1.0)
        var cursor = 0.0

        return profileStages.enumerated().map { idx, stage in
            let startX = cursor / totalWeight
            cursor += weights[idx]
            let endX = idx + 1 == profileStages.count ? 1.0 : cursor / totalWeight

            let visualKind: CurveStageVisualKind
            let normalizedY: Double
            switch stage.action {
            case .pressureConstant:
                visualKind = .pressureConstant
                normalizedY = min(max(Double(stage.targetTenths) / 120.0, 0.0), 1.0)
            case .pressureFollow:
                visualKind = .pressureFollow
                normalizedY = min(max(Double(stage.targetTenths) / 120.0, 0.0), 1.0)
            case .flow:
                visualKind = .flow
                normalizedY = min(max(Double(stage.targetTenths) / 100.0, 0.0), 1.0)
            case .bloom:
                visualKind = .bloom
                normalizedY = 0.0
            }

            let exitKind: CurveStageExitAnnotation.Kind
            switch stage.exitType {
            case .weight: exitKind = .weight
            case .time: exitKind = .time
            case .water: exitKind = .water
            }

            let annotation = CurveStageExitAnnotation(
                stageIndex: idx,
                stageNumber: idx + 1,
                stageName: stage.name,
                kind: exitKind,
                rawValue: stage.exitValue,
                isFinalStage: idx + 1 == profileStages.count
            )

            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: visualKind.isFlow,
                visualKind: visualKind,
                exitAnnotation: annotation
            )
        }
    }

    /// Converts any `CustomCurveDocument` (Schema 1/2/3 traditional or Schema 4 advanced 1–20 stages)
    /// into normalized stage segments for the unified monotone spline renderer.
    public static func stages(from document: CustomCurveDocument) -> [CurveStageSegment] {
        if let advancedProfile = document.advancedProfile {
            return stages(from: advancedProfile)
        }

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
        let pressureFollow = document.configuration?.pressureLogic == true && document.controlMode == .pressure

        return docStages.enumerated().map { idx, stage in
            let isFlow = document.controlMode == .flowRaw || document.isFlowStage(index: idx)
            let maxScale: Double = isFlow ? 100.0 : 120.0
            let normalizedY = min(max(Double(stage.target) / maxScale, 0.0), 1.0)
            let startX = cursor / totalWeight
            cursor += weights[idx]
            let endX = cursor / totalWeight
            let visualKind: CurveStageVisualKind = isFlow
                ? .flow
                : (pressureFollow ? .pressureFollow : .pressureConstant)
            return CurveStageSegment(
                startX: startX,
                endX: endX,
                normalizedY: normalizedY,
                isFlow: isFlow,
                visualKind: visualKind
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
