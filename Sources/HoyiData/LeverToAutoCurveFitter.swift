import Foundation
import HoyiProtocol
import HoyiSession

// MARK: - Public Fit Models

/// Granularity preset controlling target stage count for lever-to-auto Schema 4 curve cloning.
public enum CurveFitGranularity: String, CaseIterable, Codable, Equatable, Sendable {
    case simple
    case balanced
    case detailed

    /// Recommended stage count window for typical multi-phase lever shots.
    public var targetStageRange: ClosedRange<Int> {
        switch self {
        case .simple: return 3...4
        case .balanced: return 5...8
        case .detailed: return 8...16
        }
    }

    /// Target upper bound for bottom-up stage merging before protocol hard cap (`20`).
    public var targetMaxStages: Int {
        switch self {
        case .simple: return 4
        case .balanced: return 7
        case .detailed: return 14
        }
    }

    /// Hard granularity upper bound (never exceeds `AdvancedCurveProfile.maxStages`).
    public var hardMaxStages: Int {
        switch self {
        case .simple: return 4
        case .balanced: return 8
        case .detailed: return 16
        }
    }
}

/// Deterministic failure modes for `LeverToAutoCurveFitter.fit`.
public enum LeverToAutoCurveFitError: Error, Equatable, Sendable {
    case insufficientSamples
    case invalidFittedProfile(String)
}

/// Quantitative fit quality metrics comparing smoothed measured telemetry against the fitted Schema 4 stages.
public struct CurveFitErrorMetrics: Equatable, Sendable {
    public let pressureRmseBar: Double
    public let peakPressureDeltaBar: Double
    public let flowRmseMlPerSec: Double
    public let inferredTemperatureC: Int
    public let usedScaleWeightExits: Bool
    public let bloomStageCount: Int
    public let sourceSampleCount: Int

    public init(
        pressureRmseBar: Double,
        peakPressureDeltaBar: Double,
        flowRmseMlPerSec: Double,
        inferredTemperatureC: Int,
        usedScaleWeightExits: Bool,
        bloomStageCount: Int,
        sourceSampleCount: Int
    ) {
        self.pressureRmseBar = pressureRmseBar
        self.peakPressureDeltaBar = peakPressureDeltaBar
        self.flowRmseMlPerSec = flowRmseMlPerSec
        self.inferredTemperatureC = inferredTemperatureC
        self.usedScaleWeightExits = usedScaleWeightExits
        self.bloomStageCount = bloomStageCount
        self.sourceSampleCount = sourceSampleCount
    }
}

/// Time-aligned correspondence between a fitted Schema 4 stage and its originating source sample window.
public struct CurveFitStageSpan: Equatable, Sendable {
    public let stageIndex: Int
    public let startElapsedMs: Int64
    public let endElapsedMs: Int64
    public let meanPressureBar: Double
    public let meanWaterFlowMlPerSec: Double
    public let stage: AdvancedCurveProfile.Stage

    public var durationSeconds: Double {
        max(0.0, Double(endElapsedMs - startElapsedMs) / 1_000.0)
    }

    public init(
        stageIndex: Int,
        startElapsedMs: Int64,
        endElapsedMs: Int64,
        meanPressureBar: Double,
        meanWaterFlowMlPerSec: Double,
        stage: AdvancedCurveProfile.Stage
    ) {
        self.stageIndex = stageIndex
        self.startElapsedMs = startElapsedMs
        self.endElapsedMs = endElapsedMs
        self.meanPressureBar = meanPressureBar
        self.meanWaterFlowMlPerSec = meanWaterFlowMlPerSec
        self.stage = stage
    }
}

/// Complete validated output of `LeverToAutoCurveFitter.fit`.
public struct CurveFitResult: Equatable, Sendable {
    public let granularity: CurveFitGranularity
    public let document: CustomCurveDocument
    public let profile: AdvancedCurveProfile
    public let stageSpans: [CurveFitStageSpan]
    public let metrics: CurveFitErrorMetrics
    public let degradedWithoutScale: Bool

    public init(
        granularity: CurveFitGranularity,
        document: CustomCurveDocument,
        profile: AdvancedCurveProfile,
        stageSpans: [CurveFitStageSpan],
        metrics: CurveFitErrorMetrics,
        degradedWithoutScale: Bool
    ) {
        self.granularity = granularity
        self.document = document
        self.profile = profile
        self.stageSpans = stageSpans
        self.metrics = metrics
        self.degradedWithoutScale = degradedWithoutScale
    }
}

// MARK: - Pure Deterministic Lever-to-Auto Curve Fitter

/// Pure, deterministic, zero-BLE fitting engine that converts recorded `0x80` shot telemetry
/// (especially manual left-lever pulls) into a strictly validated Schema 4 `AdvancedCurveProfile`.
///
/// Guarantees:
/// - Deterministic pure function with zero randomness and zero external I/O.
/// - Reuses `ShotPhysicsDiagnostics` zero-phase Savitzky-Golay smoothing and `BrewTemperaturePolicy`.
/// - Maps continuous non-terminal low-flow soaks (`P < 0.8 bar && Q < 0.6 mL/s` for `>= 2.0s`) to `.bloom`.
/// - Emits strictly monotonic `.weight` exits ONLY when genuine `beverageHundredthsGram` evidence exists;
///   otherwise marks `degradedWithoutScale = true` and emits only `.water`/`.time` exits without fabricating weight.
/// - Hard-asserts `profile.validate()`, `document.validate()`, and `HotSwitchFramePolicy.permits(...)` for every stage.
public enum LeverToAutoCurveFitter {
    private static let minSampleCount = 6
    private static let minDurationMs: Int64 = 2_000
    private static let bloomMaxPressureBar = 0.8
    private static let bloomMaxFlowMlPerSec = 0.6
    private static let bloomMinDurationMs: Int64 = 2_000
    private static let minPostBloomSuffixDurationMs: Int64 = 500
    private static let initialSliceDurationMs: Int64 = 1_000
    private static let tinyTailSliceMergeThresholdMs: Int64 = 500
    private static let flowWeightInMergeCost = 0.5
    private static let flatPlateauMaxPressureRangeBar = 0.20
    private static let flatPlateauMaxFlowRangeMlPerSec = 0.20
    private static let pressureFollowSlopeThresholdBarPerSec = -0.35
    private static let flowTailSlopeThresholdBarPerSec = -0.15
    private static let flowTailCvRatioThreshold = 0.75
    private static let flowTailMinMeanFlowMlPerSec = 1.0
    private static let minScaleEvidenceSampleHundredthsGram = 50
    private static let minScaleEvidenceFinalHundredthsGram = 100
    private static let fallbackTemperatureC = 93
    private static let maxCurveNameUTF16Length = 100

    private struct SegmentBlock {
        var lo: Int
        var hi: Int
        var isBloom: Bool
    }

    private struct BlockStats {
        let count: Int
        let meanP: Double
        let stdP: Double
        let minP: Double
        let maxP: Double
        let meanQ: Double
        let stdQ: Double
        let minQ: Double
        let maxQ: Double
        let slopeP: Double

        var cvP: Double { meanP > 1e-6 ? stdP / meanP : 0.0 }
        var cvQ: Double { meanQ > 1e-6 ? stdQ / meanQ : 0.0 }
    }

    public static func fit(
        points: [ShotPoint],
        sourceName: String,
        granularity: CurveFitGranularity = .balanced,
        localeIsZh: Bool = true,
        curveId: String = CustomCurveDocument.newId()
    ) throws -> CurveFitResult {
        // 1. Filter valid active brewing samples and ensure strictly increasing timestamps.
        let filtered = filterAndNormalize(points)
        guard filtered.count >= minSampleCount,
              let firstPoint = filtered.first,
              let lastPoint = filtered.last,
              (lastPoint.elapsedMs - firstPoint.elapsedMs) >= minDurationMs else {
            throw LeverToAutoCurveFitError.insufficientSamples
        }
        let hasHydraulicActivity = filtered.contains {
            $0.pressureTenthsBar > 0 || $0.machineFlowTenthsMlPerSecond > 0 || $0.waterTenthsMl > 0
        }
        guard hasHydraulicActivity else {
            throw LeverToAutoCurveFitError.insufficientSamples
        }

        // 2. Zero-phase Savitzky-Golay smoothing via `ShotPhysicsDiagnostics` + compensated temperature inference.
        let analysis = ShotPhysicsDiagnostics.analyze(points: filtered)
        guard analysis.series.count == filtered.count else {
            throw LeverToAutoCurveFitError.invalidFittedProfile("Physics series alignment mismatch")
        }
        let smoothedP = analysis.series.map(\.smoothedPressureBar)
        let smoothedQ = analysis.series.map(\.smoothedWaterFlowMlPerSec)
        let inferredTempC = inferBrewTemperatureC(filtered: filtered, series: analysis.series)

        // 3. Detect non-terminal low-flow soak windows for `.bloom`.
        let bloomRanges = detectBloomRanges(
            filtered: filtered,
            smoothedP: smoothedP,
            smoothedQ: smoothedQ
        )

        // 4. Partition remaining runs into ~1s initial micro-slices and bottom-up merge by weighted L2 cost.
        var blocks = buildInitialBlocks(filtered: filtered, bloomRanges: bloomRanges)
        blocks = mergeFlatRedundantBlocks(
            blocks,
            filtered: filtered,
            smoothedP: smoothedP,
            smoothedQ: smoothedQ
        )
        blocks = mergeBottomUp(
            blocks,
            targetMaxStages: min(granularity.targetMaxStages, AdvancedCurveProfile.maxStages),
            smoothedP: smoothedP,
            smoothedQ: smoothedQ
        )
        blocks = enforceHardStageCap(
            blocks,
            maxStages: min(granularity.hardMaxStages, AdvancedCurveProfile.maxStages),
            filtered: filtered
        )
        guard !blocks.isEmpty else {
            throw LeverToAutoCurveFitError.insufficientSamples
        }

        // 5. Compute per-block statistics & classify stage actions within protocol ranges.
        let statsList = blocks.map { computeStats(block: $0, filtered: filtered, smoothedP: smoothedP, smoothedQ: smoothedQ) }
        let totalDurationMs = max(Int64(1), lastPoint.elapsedMs - firstPoint.elapsedMs)
        let classified = classifyActions(
            blocks: blocks,
            statsList: statsList,
            filtered: filtered,
            firstMs: firstPoint.elapsedMs,
            totalDurationMs: totalDurationMs
        )

        // 6. Detect genuine net beverage weight evidence (never fabricate from gross weight).
        let netWeights = filtered.compactMap(\.beverageHundredthsGram)
        let hasScaleEvidence = netWeights.contains(where: { $0 >= minScaleEvidenceSampleHundredthsGram })
            && (netWeights.last ?? 0) >= minScaleEvidenceFinalHundredthsGram
        let degradedWithoutScale = !hasScaleEvidence

        let rawNames = buildStageNames(
            classified: classified,
            localeIsZh: localeIsZh
        )

        let builtStages = buildStages(
            blocks: blocks,
            classified: classified,
            names: rawNames,
            filtered: filtered,
            hasScaleEvidence: hasScaleEvidence,
            finalNetWeightHundredths: netWeights.last ?? 0
        )

        let profile = AdvancedCurveProfile(
            stages: builtStages,
            compensationHundredthsGram: 0
        ).withMonotonicWeights()

        // Ensure stage spans mirror the normalized profile 1:1.
        var spans: [CurveFitStageSpan] = []
        spans.reserveCapacity(profile.stages.count)
        for (idx, block) in blocks.enumerated() {
            let startMs = filtered[block.lo].elapsedMs
            let endMs = spanEndElapsedMs(hi: block.hi, in: filtered)
            spans.append(
                CurveFitStageSpan(
                    stageIndex: idx,
                    startElapsedMs: startMs,
                    endElapsedMs: endMs,
                    meanPressureBar: statsList[idx].meanP,
                    meanWaterFlowMlPerSec: statsList[idx].meanQ,
                    stage: profile.stages[idx]
                )
            )
        }

        // 7. Assemble Schema 4 `CustomCurveDocument` and hard-assert every protocol & hot-switch invariant.
        let controlMode: CustomCurveDocument.ControlMode =
            (profile.hasFlow && !profile.hasPressure) ? .flow : .pressure
        let curveName = buildCurveName(sourceName: sourceName, localeIsZh: localeIsZh)
        let document = CustomCurveDocument(
            id: curveId,
            name: curveName,
            temperatureC: inferredTempC,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: controlMode,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: nil,
            advancedProfile: profile
        )

        do {
            try profile.validate()
            try document.validate()
        } catch {
            throw LeverToAutoCurveFitError.invalidFittedProfile("\(error)")
        }

        let safetyBudget = profile.totalSafetyWaterBudgetMl
        for idx in profile.stages.indices {
            let params: StartParameters
            do {
                params = try profile.buildStageParameters(
                    stageIndex: idx,
                    temperatureC: inferredTempC,
                    remainingSafetyWaterMl: safetyBudget
                )
            } catch {
                throw LeverToAutoCurveFitError.invalidFittedProfile(
                    "Stage \(idx + 1) hot-switch frame build failed: \(error)"
                )
            }
            guard HotSwitchFramePolicy.permits(params) else {
                throw LeverToAutoCurveFitError.invalidFittedProfile(
                    "Stage \(idx + 1) rejected by HotSwitchFramePolicy"
                )
            }
        }

        // 8. Compute error metrics against smoothed telemetry.
        let metrics = computeMetrics(
            blocks: blocks,
            spans: spans,
            smoothedP: smoothedP,
            smoothedQ: smoothedQ,
            inferredTemperatureC: inferredTempC,
            usedScaleWeightExits: profile.stages.contains { $0.exitType == .weight },
            bloomStageCount: profile.stages.filter { $0.action == .bloom }.count,
            sourceSampleCount: filtered.count
        )

        return CurveFitResult(
            granularity: granularity,
            document: document,
            profile: profile,
            stageSpans: spans,
            metrics: metrics,
            degradedWithoutScale: degradedWithoutScale
        )
    }

    // MARK: - Step 1: Filtering & Normalization

    private static func filterAndNormalize(_ points: [ShotPoint]) -> [ShotPoint] {
        let active = points.filter { $0.elapsedMs >= 0 && $0.brewing != false }
        guard !active.isEmpty else { return [] }

        var strictlyOrdered = true
        for idx in 1..<active.count {
            if active[idx].elapsedMs <= active[idx - 1].elapsedMs {
                strictlyOrdered = false
                break
            }
        }
        if strictlyOrdered {
            return active
        }

        var dedup: [ShotPoint] = []
        dedup.reserveCapacity(active.count)
        for point in active.sorted(by: { $0.elapsedMs < $1.elapsedMs }) {
            if let last = dedup.last, last.elapsedMs == point.elapsedMs {
                dedup[dedup.count - 1] = point
            } else {
                dedup.append(point)
            }
        }
        return dedup
    }

    // MARK: - Step 2: Temperature Inference

    private static func inferBrewTemperatureC(
        filtered: [ShotPoint],
        series: [ShotPhysicsSeriesPoint]
    ) -> Int {
        var effectiveTemps: [Double] = []
        var allValidTemps: [Double] = []
        effectiveTemps.reserveCapacity(filtered.count)
        allValidTemps.reserveCapacity(filtered.count)

        for idx in filtered.indices {
            let point = filtered[idx]
            let correctedHundredths = BrewTemperaturePolicy.correctedTemperatureOrRaw(
                rawHundredthsC: point.temperatureHundredthsC,
                compensationTenthsC: point.brewCompensationTenthsC
            )
            let tempC = Double(correctedHundredths) / 100.0
            guard tempC.isFinite, tempC >= ShotPhysicsDiagnostics.minValidTemperatureC else {
                continue
            }
            allValidTemps.append(tempC)
            if series[idx].inEffectiveZone {
                effectiveTemps.append(tempC)
            }
        }

        let source = effectiveTemps.isEmpty ? allValidTemps : effectiveTemps
        let medianTemp = median(of: source) ?? Double(fallbackTemperatureC)
        let rounded = Int(medianTemp.rounded())
        return clamp(
            rounded,
            min: CustomCurveDocument.temperatureRange.lowerBound,
            max: CustomCurveDocument.temperatureRange.upperBound
        )
    }

    private static func median(of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    // MARK: - Step 3: Bloom Detection

    private static func spanEndElapsedMs(hi: Int, in filtered: [ShotPoint]) -> Int64 {
        if hi + 1 < filtered.count {
            let gap = filtered[hi + 1].elapsedMs - filtered[hi].elapsedMs
            if gap <= ShotPhysicsDiagnostics.continuousGapMaxMs {
                return filtered[hi + 1].elapsedMs
            }
        }
        return filtered[hi].elapsedMs
    }

    private static func isLowFlowSoakSample(
        at index: Int,
        filtered: [ShotPoint],
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> Bool {
        let rawP = max(0.0, Double(filtered[index].pressureTenthsBar) / 10.0)
        let rawQ = max(0.0, Double(filtered[index].machineFlowTenthsMlPerSecond) / 10.0)
        if rawP < bloomMaxPressureBar && rawQ < bloomMaxFlowMlPerSec {
            return true
        }
        return smoothedP[index] < bloomMaxPressureBar
            && smoothedQ[index] < bloomMaxFlowMlPerSec
            && rawP < 1.5
            && rawQ < 1.2
    }

    private static func detectBloomRanges(
        filtered: [ShotPoint],
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> [ClosedRange<Int>] {
        var ranges: [ClosedRange<Int>] = []
        let n = filtered.count
        var idx = 0

        while idx < n {
            if isLowFlowSoakSample(at: idx, filtered: filtered, smoothedP: smoothedP, smoothedQ: smoothedQ) {
                let runLo = idx
                while idx + 1 < n
                    && isLowFlowSoakSample(at: idx + 1, filtered: filtered, smoothedP: smoothedP, smoothedQ: smoothedQ)
                    && (filtered[idx + 1].elapsedMs - filtered[idx].elapsedMs) <= ShotPhysicsDiagnostics.continuousGapMaxMs
                {
                    idx += 1
                }
                let runHi = idx
                let durationMs = spanEndElapsedMs(hi: runHi, in: filtered) - filtered[runLo].elapsedMs

                // Require continuous >= 2.0s AND genuine non-terminal post-soak extraction.
                if durationMs >= bloomMinDurationMs && runHi < n - 1 {
                    let suffixStart = runHi + 1
                    let suffixDurationMs = filtered[n - 1].elapsedMs - filtered[suffixStart].elapsedMs
                    let suffixCount = n - suffixStart
                    let suffixHasActiveExtraction = (suffixStart..<n).contains {
                        smoothedP[$0] >= 1.2 || smoothedQ[$0] >= 0.8
                    }
                    if suffixHasActiveExtraction && (suffixDurationMs >= minPostBloomSuffixDurationMs || suffixCount >= 3) {
                        ranges.append(runLo...runHi)
                    }
                }
            }
            idx += 1
        }
        return ranges
    }

    // MARK: - Step 4: Micro-Slicing & Bottom-Up Ward Merge

    private static func buildInitialBlocks(
        filtered: [ShotPoint],
        bloomRanges: [ClosedRange<Int>]
    ) -> [SegmentBlock] {
        var blocks: [SegmentBlock] = []
        let n = filtered.count
        var cursor = 0

        for bloom in bloomRanges {
            if cursor < bloom.lowerBound {
                appendMicroSlices(from: cursor, to: bloom.lowerBound - 1, filtered: filtered, into: &blocks)
            }
            blocks.append(SegmentBlock(lo: bloom.lowerBound, hi: bloom.upperBound, isBloom: true))
            cursor = bloom.upperBound + 1
        }
        if cursor < n {
            appendMicroSlices(from: cursor, to: n - 1, filtered: filtered, into: &blocks)
        }
        return blocks
    }

    private static func appendMicroSlices(
        from runLo: Int,
        to runHi: Int,
        filtered: [ShotPoint],
        into blocks: inout [SegmentBlock]
    ) {
        guard runLo <= runHi else { return }
        let startCount = blocks.count
        var lo = runLo

        while lo <= runHi {
            var hi = lo
            let startMs = filtered[lo].elapsedMs
            while hi + 1 <= runHi && (filtered[hi + 1].elapsedMs - startMs) < initialSliceDurationMs {
                hi += 1
            }
            blocks.append(SegmentBlock(lo: lo, hi: hi, isBloom: false))
            lo = hi + 1
        }

        // Absorb a tiny trailing remainder sliver into its preceding sibling within the same run.
        if blocks.count - startCount >= 2 {
            let last = blocks[blocks.count - 1]
            let tailDurationMs = spanEndElapsedMs(hi: last.hi, in: filtered) - filtered[last.lo].elapsedMs
            if tailDurationMs < tinyTailSliceMergeThresholdMs {
                blocks[blocks.count - 2].hi = last.hi
                blocks.removeLast()
            }
        }
    }

    /// Collapses adjacent non-bloom blocks that form a truly flat constant plateau
    /// (verified via full combined `[min, max]` range so gradual ramps are never collapsed).
    private static func mergeFlatRedundantBlocks(
        _ initial: [SegmentBlock],
        filtered: [ShotPoint],
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> [SegmentBlock] {
        var blocks = initial
        while blocks.count > 1 {
            var bestIdx: Int?
            var bestCost = Double.infinity

            for i in 0..<(blocks.count - 1) {
                let left = blocks[i]
                let right = blocks[i + 1]
                guard !left.isBloom && !right.isBloom else { continue }

                var minP = Double.infinity
                var maxP = -Double.infinity
                var minQ = Double.infinity
                var maxQ = -Double.infinity
                for idx in left.lo...right.hi {
                    let p = smoothedP[idx]
                    let q = smoothedQ[idx]
                    if p < minP { minP = p }
                    if p > maxP { maxP = p }
                    if q < minQ { minQ = q }
                    if q > maxQ { maxQ = q }
                }
                guard (maxP - minP) <= flatPlateauMaxPressureRangeBar,
                      (maxQ - minQ) <= flatPlateauMaxFlowRangeMlPerSec else {
                    continue
                }
                let cost = wardMergeCost(left: left, right: right, smoothedP: smoothedP, smoothedQ: smoothedQ)
                if cost < bestCost - 1e-12 {
                    bestCost = cost
                    bestIdx = i
                }
            }

            guard let mergeAt = bestIdx else { break }
            blocks[mergeAt].hi = blocks[mergeAt + 1].hi
            blocks.remove(at: mergeAt + 1)
        }
        return blocks
    }

    /// Iteratively merges adjacent non-bloom blocks using minimum incremental weighted L2 cost (Ward's criterion).
    private static func mergeBottomUp(
        _ initial: [SegmentBlock],
        targetMaxStages: Int,
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> [SegmentBlock] {
        var blocks = initial
        while blocks.count > targetMaxStages {
            var bestIdx: Int?
            var bestCost = Double.infinity
            var bestCombinedCount = Int.max

            for i in 0..<(blocks.count - 1) {
                let left = blocks[i]
                let right = blocks[i + 1]
                guard !left.isBloom && !right.isBloom else { continue }

                let cost = wardMergeCost(left: left, right: right, smoothedP: smoothedP, smoothedQ: smoothedQ)
                let combinedCount = right.hi - left.lo + 1
                if cost < bestCost - 1e-12 || (abs(cost - bestCost) <= 1e-12 && combinedCount < bestCombinedCount) {
                    bestCost = cost
                    bestCombinedCount = combinedCount
                    bestIdx = i
                }
            }

            guard let mergeAt = bestIdx else { break }
            blocks[mergeAt].hi = blocks[mergeAt + 1].hi
            blocks.remove(at: mergeAt + 1)
        }
        return blocks
    }

    /// Safety cap guaranteeing output never exceeds `maxStages` (protocol hard cap 20) even under pathological inputs.
    private static func enforceHardStageCap(
        _ initial: [SegmentBlock],
        maxStages: Int,
        filtered: [ShotPoint]
    ) -> [SegmentBlock] {
        var blocks = initial
        while blocks.count > maxStages && blocks.count > 1 {
            var bestIdx = 0
            var bestScore = Int64.max
            for i in 0..<(blocks.count - 1) {
                let left = blocks[i]
                let right = blocks[i + 1]
                let dur = spanEndElapsedMs(hi: right.hi, in: filtered) - filtered[left.lo].elapsedMs
                let bloomPenalty: Int64 = (left.isBloom || right.isBloom) ? 10_000_000 : 0
                let score = bloomPenalty + dur
                if score < bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            let mergedIsBloom = blocks[bestIdx].isBloom && blocks[bestIdx + 1].isBloom
            blocks[bestIdx] = SegmentBlock(
                lo: blocks[bestIdx].lo,
                hi: blocks[bestIdx + 1].hi,
                isBloom: mergedIsBloom
            )
            blocks.remove(at: bestIdx + 1)
        }
        return blocks
    }

    private static func wardMergeCost(
        left: SegmentBlock,
        right: SegmentBlock,
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> Double {
        let countL = Double(left.hi - left.lo + 1)
        let countR = Double(right.hi - right.lo + 1)
        var sumPL = 0.0
        var sumQL = 0.0
        for idx in left.lo...left.hi {
            sumPL += smoothedP[idx]
            sumQL += smoothedQ[idx]
        }
        var sumPR = 0.0
        var sumQR = 0.0
        for idx in right.lo...right.hi {
            sumPR += smoothedP[idx]
            sumQR += smoothedQ[idx]
        }
        let dP = (sumPL / countL) - (sumPR / countR)
        let dQ = (sumQL / countL) - (sumQR / countR)
        return ((countL * countR) / (countL + countR)) * (dP * dP + flowWeightInMergeCost * dQ * dQ)
    }

    // MARK: - Step 5: Statistics & Action Classification

    private static func computeStats(
        block: SegmentBlock,
        filtered: [ShotPoint],
        smoothedP: [Double],
        smoothedQ: [Double]
    ) -> BlockStats {
        let count = block.hi - block.lo + 1
        var sumP = 0.0
        var sumQ = 0.0
        var minP = Double.infinity
        var maxP = -Double.infinity
        var minQ = Double.infinity
        var maxQ = -Double.infinity

        for idx in block.lo...block.hi {
            let p = smoothedP[idx]
            let q = smoothedQ[idx]
            sumP += p
            sumQ += q
            if p < minP { minP = p }
            if p > maxP { maxP = p }
            if q < minQ { minQ = q }
            if q > maxQ { maxQ = q }
        }
        let meanP = sumP / Double(count)
        let meanQ = sumQ / Double(count)

        var varP = 0.0
        var varQ = 0.0
        for idx in block.lo...block.hi {
            let dp = smoothedP[idx] - meanP
            let dq = smoothedQ[idx] - meanQ
            varP += dp * dp
            varQ += dq * dq
        }
        let stdP = sqrt(varP / Double(count))
        let stdQ = sqrt(varQ / Double(count))

        let slopeP: Double
        if count >= 2 {
            let t0 = Double(filtered[block.lo].elapsedMs) / 1_000.0
            let t1 = Double(filtered[block.hi].elapsedMs) / 1_000.0
            if (t1 - t0) >= 0.4 {
                slopeP = olsSlope(
                    xs: (block.lo...block.hi).map { Double(filtered[$0].elapsedMs) / 1_000.0 },
                    ys: (block.lo...block.hi).map { smoothedP[$0] }
                ) ?? 0.0
            } else {
                slopeP = 0.0
            }
        } else {
            slopeP = 0.0
        }

        return BlockStats(
            count: count,
            meanP: meanP,
            stdP: stdP,
            minP: minP,
            maxP: maxP,
            meanQ: meanQ,
            stdQ: stdQ,
            minQ: minQ,
            maxQ: maxQ,
            slopeP: slopeP
        )
    }

    private static func olsSlope(xs: [Double], ys: [Double]) -> Double? {
        let n = xs.count
        guard n >= 2, n == ys.count else { return nil }
        let meanX = xs.reduce(0.0, +) / Double(n)
        let meanY = ys.reduce(0.0, +) / Double(n)
        var num = 0.0
        var den = 0.0
        for i in 0..<n {
            let dx = xs[i] - meanX
            num += dx * (ys[i] - meanY)
            den += dx * dx
        }
        guard den > 1e-9 else { return nil }
        let slope = num / den
        return slope.isFinite ? slope : nil
    }

    private static func classifyActions(
        blocks: [SegmentBlock],
        statsList: [BlockStats],
        filtered: [ShotPoint],
        firstMs: Int64,
        totalDurationMs: Int64
    ) -> [(action: AdvancedCurveProfile.StageAction, targetTenths: Int)] {
        let total = blocks.count
        return blocks.indices.map { idx in
            let block = blocks[idx]
            let stats = statsList[idx]
            if block.isBloom {
                return (.bloom, 0)
            }

            let startFrac = Double(filtered[block.lo].elapsedMs - firstMs) / Double(totalDurationMs)
            let isTailStage = (idx == total - 1 && total >= 2) || (total >= 4 && startFrac >= 0.65)

            if isTailStage
                && stats.slopeP < flowTailSlopeThresholdBarPerSec
                && stats.cvP > 0.02
                && stats.cvQ < stats.cvP * flowTailCvRatioThreshold
                && stats.meanQ >= flowTailMinMeanFlowMlPerSec
            {
                let target = clamp(Int((stats.meanQ * 10.0).rounded()), min: 10, max: 100)
                return (.flow, target)
            }

            if stats.slopeP < pressureFollowSlopeThresholdBarPerSec {
                let target = clamp(Int((stats.meanP * 10.0).rounded()), min: 10, max: 120)
                return (.pressureFollow, target)
            }

            let target = clamp(Int((stats.meanP * 10.0).rounded()), min: 10, max: 120)
            return (.pressureConstant, target)
        }
    }

    // MARK: - Step 6: Exit Condition Mapping

    private static func buildStages(
        blocks: [SegmentBlock],
        classified: [(action: AdvancedCurveProfile.StageAction, targetTenths: Int)],
        names: [String],
        filtered: [ShotPoint],
        hasScaleEvidence: Bool,
        finalNetWeightHundredths: Int
    ) -> [AdvancedCurveProfile.Stage] {
        let lastNonBloomIdx = blocks.lastIndex(where: { !$0.isBloom })
        let finalRoundedWeight = clamp(
            roundToStep10(finalNetWeightHundredths),
            min: AdvancedCurveProfile.minWeightExitHundredthsGram,
            max: AdvancedCurveProfile.maxWeightExitHundredthsGram
        )
        let firstWaterOffset = filtered[0].waterTenthsMl <= 20 ? 0 : filtered[0].waterTenthsMl

        var lastEmittedWeightExit = 0
        var stages: [AdvancedCurveProfile.Stage] = []
        stages.reserveCapacity(blocks.count)

        for idx in blocks.indices {
            let block = blocks[idx]
            let (action, targetTenths) = classified[idx]
            let durationMs = max(
                Int64(0),
                spanEndElapsedMs(hi: block.hi, in: filtered) - filtered[block.lo].elapsedMs
            )
            let clampedDurationSec = clamp(
                Int((Double(durationMs) / 1_000.0).rounded()),
                min: AdvancedCurveProfile.minTimeExitSeconds,
                max: AdvancedCurveProfile.maxTimeExitSeconds
            )

            if action == .bloom {
                stages.append(
                    AdvancedCurveProfile.Stage(
                        name: names[idx],
                        action: .bloom,
                        targetTenths: 0,
                        exitType: .time,
                        exitValue: clampedDurationSec
                    )
                )
                continue
            }

            // Compute stage water volume delta in tenths of mL.
            let stageWaterStart = (block.lo == 0) ? firstWaterOffset : filtered[block.lo - 1].waterTenthsMl
            var stageWaterEnd = stageWaterStart
            for i in block.lo...block.hi {
                if filtered[i].waterTenthsMl > stageWaterEnd {
                    stageWaterEnd = filtered[i].waterTenthsMl
                }
            }
            let deltaWaterTenths = max(0, stageWaterEnd - stageWaterStart)
            let roundedWaterTenths = roundToStep10(deltaWaterTenths)

            // Resolve exit condition: `.weight` ONLY with real net beverage evidence & strict >= 0.5g monotonic spacing.
            let exitType: AdvancedCurveProfile.ExitConditionType
            let exitValue: Int

            if hasScaleEvidence {
                let stageEndNet = latestNetBeverageWeight(upTo: block.hi, in: filtered) ?? 0
                let roundedStageWeight = min(roundToStep10(stageEndNet), finalRoundedWeight)
                let minStep = AdvancedCurveProfile.minWeightExitHundredthsGram

                if idx == lastNonBloomIdx,
                   finalRoundedWeight >= lastEmittedWeightExit + minStep {
                    exitType = .weight
                    exitValue = finalRoundedWeight
                    lastEmittedWeightExit = finalRoundedWeight
                } else if idx != lastNonBloomIdx,
                          roundedStageWeight >= lastEmittedWeightExit + minStep,
                          (finalRoundedWeight - roundedStageWeight) >= minStep {
                    exitType = .weight
                    exitValue = roundedStageWeight
                    lastEmittedWeightExit = roundedStageWeight
                } else if roundedWaterTenths >= AdvancedCurveProfile.minWaterExitTenths {
                    exitType = .water
                    exitValue = clamp(
                        roundedWaterTenths,
                        min: AdvancedCurveProfile.minWaterExitTenths,
                        max: AdvancedCurveProfile.maxWaterExitTenths
                    )
                } else {
                    exitType = .time
                    exitValue = clampedDurationSec
                }
            } else {
                // Honest unscaled degradation: prefer `.water` when delta >= 5 mL, else `.time`.
                if roundedWaterTenths >= AdvancedCurveProfile.minWaterExitTenths {
                    exitType = .water
                    exitValue = clamp(
                        roundedWaterTenths,
                        min: AdvancedCurveProfile.minWaterExitTenths,
                        max: AdvancedCurveProfile.maxWaterExitTenths
                    )
                } else {
                    exitType = .time
                    exitValue = clampedDurationSec
                }
            }

            stages.append(
                AdvancedCurveProfile.Stage(
                    name: names[idx],
                    action: action,
                    targetTenths: targetTenths,
                    exitType: exitType,
                    exitValue: exitValue
                )
            )
        }

        return stages
    }

    private static func latestNetBeverageWeight(upTo index: Int, in filtered: [ShotPoint]) -> Int? {
        for i in stride(from: index, through: 0, by: -1) {
            if let net = filtered[i].beverageHundredthsGram {
                return max(0, net)
            }
        }
        return nil
    }

    // MARK: - Step 7: Natural Barista Naming

    private static func buildCurveName(sourceName: String, localeIsZh: Bool) -> String {
        let trimmed = sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: String
        if trimmed.isEmpty {
            base = localeIsZh ? "手拉克隆曲线" : "Cloned Lever Curve"
        } else if trimmed.localizedCaseInsensitiveContains("克隆") || trimmed.localizedCaseInsensitiveContains("clone") {
            base = trimmed
        } else {
            base = localeIsZh ? "\(trimmed) · 克隆" : "\(trimmed) · Clone"
        }
        return truncateUTF16(base, maxUnits: maxCurveNameUTF16Length)
    }

    private static func buildStageNames(
        classified: [(action: AdvancedCurveProfile.StageAction, targetTenths: Int)],
        localeIsZh: Bool
    ) -> [String] {
        let total = classified.count
        let peakPressureTarget = classified
            .filter { $0.action.isPressure }
            .map(\.targetTenths)
            .max() ?? 0
        let peakPressureIndex = classified.firstIndex(where: {
            $0.action.isPressure && $0.targetTenths == peakPressureTarget
        }) ?? 0

        let rawNames: [String] = classified.enumerated().map { idx, item in
            switch item.action {
            case .bloom:
                return localeIsZh ? "停泵闷蒸" : "Bloom Soak"
            case .flow:
                if idx == 0 {
                    return localeIsZh ? "定流润粉" : "Flow Wet"
                } else if idx == total - 1 && total >= 2 {
                    return localeIsZh ? "定流收尾" : "Flow Finish"
                } else {
                    return localeIsZh ? "定流萃取" : "Flow Brew"
                }
            case .pressureFollow:
                if idx == total - 1 && total >= 2 {
                    return localeIsZh ? "降压收尾" : "Taper Finish"
                }
                return localeIsZh ? "自然降压" : "Pressure Taper"
            case .pressureConstant:
                if idx == 0 && item.targetTenths <= 45 {
                    return localeIsZh ? "低压预浸" : "Pre-infuse"
                }
                if idx == total - 1 && total >= 2 {
                    if peakPressureTarget - item.targetTenths >= 10 {
                        return localeIsZh ? "降压收尾" : "Taper Finish"
                    }
                    return localeIsZh ? "恒压收尾" : "Finish"
                }
                if peakPressureTarget > 0 && abs(item.targetTenths - peakPressureTarget) <= 5 {
                    return localeIsZh ? "恒压主萃" : "Main Brew"
                }
                if idx < peakPressureIndex {
                    return localeIsZh ? "平稳建压" : "Ramp Up"
                }
                return localeIsZh ? "阶梯降压" : "Step Down"
            }
        }

        // Disambiguate duplicate stage names deterministically while staying <= 40 UTF-16 units.
        var totals: [String: Int] = [:]
        for name in rawNames {
            totals[name, default: 0] += 1
        }
        var seen: [String: Int] = [:]
        return rawNames.map { name in
            let resolved: String
            if (totals[name] ?? 0) > 1 {
                let seq = (seen[name] ?? 0) + 1
                seen[name] = seq
                resolved = "\(name) \(seq)"
            } else {
                resolved = name
            }
            return truncateUTF16(resolved, maxUnits: AdvancedCurveProfile.maxStageNameLength)
        }
    }

    private static func truncateUTF16(_ text: String, maxUnits: Int) -> String {
        guard text.utf16.count > maxUnits else { return text }
        var out = ""
        var units = 0
        for ch in text {
            let len = ch.utf16.count
            if units + len > maxUnits { break }
            out.append(ch)
            units += len
        }
        return out
    }

    // MARK: - Step 8: Fit Error Metrics

    private static func computeMetrics(
        blocks: [SegmentBlock],
        spans: [CurveFitStageSpan],
        smoothedP: [Double],
        smoothedQ: [Double],
        inferredTemperatureC: Int,
        usedScaleWeightExits: Bool,
        bloomStageCount: Int,
        sourceSampleCount: Int
    ) -> CurveFitErrorMetrics {
        var sqErrP = 0.0
        var sqErrQ = 0.0
        var sampleCount = 0
        var fittedPeakP = 0.0

        for (idx, block) in blocks.enumerated() {
            let span = spans[idx]
            let stage = span.stage
            let expectedP: Double
            let expectedQ: Double

            switch stage.action {
            case .bloom:
                expectedP = 0.0
                expectedQ = 0.0
            case .pressureConstant, .pressureFollow:
                expectedP = Double(stage.targetTenths) / 10.0
                expectedQ = span.meanWaterFlowMlPerSec
            case .flow:
                expectedP = span.meanPressureBar
                expectedQ = Double(stage.targetTenths) / 10.0
            }

            if expectedP > fittedPeakP {
                fittedPeakP = expectedP
            }

            for i in block.lo...block.hi {
                let dp = smoothedP[i] - expectedP
                let dq = smoothedQ[i] - expectedQ
                sqErrP += dp * dp
                sqErrQ += dq * dq
                sampleCount += 1
            }
        }

        let actualPeakP = smoothedP.max() ?? 0.0
        let denom = Double(max(1, sampleCount))
        let pressureRmse = sqrt(sqErrP / denom)
        let flowRmse = sqrt(sqErrQ / denom)
        let peakDelta = abs(fittedPeakP - actualPeakP)

        return CurveFitErrorMetrics(
            pressureRmseBar: pressureRmse.isFinite ? pressureRmse : 0.0,
            peakPressureDeltaBar: peakDelta.isFinite ? peakDelta : 0.0,
            flowRmseMlPerSec: flowRmse.isFinite ? flowRmse : 0.0,
            inferredTemperatureC: inferredTemperatureC,
            usedScaleWeightExits: usedScaleWeightExits,
            bloomStageCount: bloomStageCount,
            sourceSampleCount: sourceSampleCount
        )
    }

    // MARK: - Numeric Helpers

    private static func roundToStep10(_ value: Int) -> Int {
        guard value > 0 else { return 0 }
        return ((value + 5) / 10) * 10
    }

    private static func clamp(_ value: Int, min lower: Int, max upper: Int) -> Int {
        Swift.min(Swift.max(value, lower), upper)
    }
}
