import Foundation
import HoyiProtocol

// MARK: - Curve Stage Specification for Software Water-Threshold Stage Estimation

/// Single stage target and cumulative water threshold extracted from a HOYI curve recipe.
public struct ShotPhysicsCurveStageSpec: Equatable, Sendable {
    public let stageIndex: Int
    public let controlMode: String
    public let targetValue: Double
    public let stageWaterMl: Double
    public let cumulativeWaterThresholdMl: Double

    public init(
        stageIndex: Int,
        controlMode: String,
        targetValue: Double,
        stageWaterMl: Double,
        cumulativeWaterThresholdMl: Double
    ) {
        self.stageIndex = stageIndex
        self.controlMode = controlMode
        self.targetValue = targetValue
        self.stageWaterMl = stageWaterMl
        self.cumulativeWaterThresholdMl = cumulativeWaterThresholdMl
    }
}

/// Read-only curve recipe reference used solely for software water-threshold stage estimation.
public struct ShotPhysicsCurveReference: Equatable, Sendable {
    public let curveId: String
    public let curveName: String?
    public let stages: [ShotPhysicsCurveStageSpec]

    public init(
        curveId: String,
        curveName: String? = nil,
        stages: [ShotPhysicsCurveStageSpec]
    ) {
        self.curveId = curveId
        self.curveName = curveName
        self.stages = stages
    }

    public init(factoryCurve: FactoryCurve) {
        let count = min(max(factoryCurve.segmentCount, 0), min(factoryCurve.targets.count, factoryCurve.segmentFlowMl.count))
        var cumulative = 0.0
        var specs: [ShotPhysicsCurveStageSpec] = []
        specs.reserveCapacity(count)
        for idx in 0..<count {
            let isFlow = factoryCurve.variableFlowLogic && idx > 0
            let waterMl = max(0.0, Double(factoryCurve.segmentFlowMl[idx]))
            cumulative += waterMl
            specs.append(
                ShotPhysicsCurveStageSpec(
                    stageIndex: idx + 1,
                    controlMode: isFlow ? "flow" : "pressure",
                    targetValue: Double(factoryCurve.targets[idx]) / 10.0,
                    stageWaterMl: waterMl,
                    cumulativeWaterThresholdMl: cumulative
                )
            )
        }
        self.curveId = factoryCurve.id
        self.curveName = factoryCurve.name
        self.stages = specs
    }

    public init(customDocument: CustomCurveDocument) {
        var cumulative = 0.0
        var specs: [ShotPhysicsCurveStageSpec] = []
        specs.reserveCapacity(customDocument.stages.count)
        for (idx, stage) in customDocument.stages.enumerated() {
            let isFlow = customDocument.isFlowStage(index: idx)
            let waterMl = max(0.0, Double(stage.waterTenthsMl) / 10.0)
            cumulative += waterMl
            specs.append(
                ShotPhysicsCurveStageSpec(
                    stageIndex: idx + 1,
                    controlMode: isFlow ? "flow" : "pressure",
                    targetValue: Double(stage.target) / 10.0,
                    stageWaterMl: waterMl,
                    cumulativeWaterThresholdMl: cumulative
                )
            )
        }
        self.curveId = customDocument.id
        self.curveName = customDocument.name
        self.stages = specs
    }
}

// MARK: - Software-Estimated Stage Transition & Physics Diagnostics Models

/// Software-estimated stage interval derived from cumulative `waterTenthsMl` thresholds.
/// Explicitly labeled as an estimate (`estimationBasis == "software_water_threshold"`) rather than
/// hardware stage-change telemetry.
public struct EstimatedStageTransition: Equatable, Codable, Sendable {
    public static let softwareWaterThresholdBasis = "software_water_threshold"

    public let stageIndex: Int
    public let controlMode: String
    public let targetValue: Double
    public let thresholdWaterMl: Double
    public let startSeconds: Double
    public let endSeconds: Double
    public let meanPressureBar: Double?
    public let meanWaterFlowMlPerSec: Double?
    public let meanTemperatureC: Double?
    public let sampleCount: Int
    public let estimationBasis: String

    public init(
        stageIndex: Int,
        controlMode: String,
        targetValue: Double,
        thresholdWaterMl: Double,
        startSeconds: Double,
        endSeconds: Double,
        meanPressureBar: Double?,
        meanWaterFlowMlPerSec: Double?,
        meanTemperatureC: Double?,
        sampleCount: Int,
        estimationBasis: String = EstimatedStageTransition.softwareWaterThresholdBasis
    ) {
        self.stageIndex = stageIndex
        self.controlMode = controlMode
        self.targetValue = targetValue
        self.thresholdWaterMl = thresholdWaterMl
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.meanPressureBar = meanPressureBar
        self.meanWaterFlowMlPerSec = meanWaterFlowMlPerSec
        self.meanTemperatureC = meanTemperatureC
        self.sampleCount = sampleCount
        self.estimationBasis = estimationBasis
    }
}

/// Single time-aligned physics diagnostics sample derived from smoothed `0x80` telemetry.
public struct ShotPhysicsSeriesPoint: Equatable, Sendable {
    public let elapsedMs: Int64
    public let smoothedPressureBar: Double
    public let smoothedWaterFlowMlPerSec: Double
    public let inEffectiveZone: Bool
    /// Puck hydraulic resistance `R = P / Q_in` (`bar / (mL/s)`), clamped and `nil` outside the effective zone.
    public let puckResistanceBarPerMlS: Double?
    /// Puck hydraulic conductance `C = Q_in / P` (`mL / (s·bar)`), clamped and `nil` outside the effective zone.
    public let conductanceMlSPerBar: Double?
    /// Local rate of conductance change `dC/dt` (`mL / (s²·bar)`), `nil` outside continuous effective segments.
    public let conductanceDerivative: Double?
    /// True at the peak point of each detected transient positive `dC/dt` channeling spike cluster.
    public let isChannelSpike: Bool

    public var elapsedSeconds: Double {
        Double(elapsedMs) / 1_000.0
    }

    public init(
        elapsedMs: Int64,
        smoothedPressureBar: Double,
        smoothedWaterFlowMlPerSec: Double,
        inEffectiveZone: Bool,
        puckResistanceBarPerMlS: Double?,
        conductanceMlSPerBar: Double?,
        conductanceDerivative: Double?,
        isChannelSpike: Bool
    ) {
        self.elapsedMs = elapsedMs
        self.smoothedPressureBar = smoothedPressureBar
        self.smoothedWaterFlowMlPerSec = smoothedWaterFlowMlPerSec
        self.inEffectiveZone = inEffectiveZone
        self.puckResistanceBarPerMlS = puckResistanceBarPerMlS
        self.conductanceMlSPerBar = conductanceMlSPerBar
        self.conductanceDerivative = conductanceDerivative
        self.isChannelSpike = isChannelSpike
    }
}

/// Authoritative single-shot physics summary shared 1:1 across UI, `DomainReadOnlyQuery`, HOYI.AI, and Open MCP.
public struct ShotPhysicsSummary: Equatable, Codable, Sendable {
    /// Canonical JSON keys guaranteed 1:1 between `ShotPhysicsSummary`, `DomainReadOnlyQuery`,
    /// `ExtractionSamplesProjection`, `AiPromptTemplates`, and `OpenMcpToolRegistry`.
    public enum JSONKey {
        public static let physicsDiagnostics = "physicsDiagnostics"
        public static let firstDripSeconds = "firstDripSeconds"
        public static let machinePlusPuckRetentionMl = "machinePlusPuckRetentionMl"
        public static let meanPuckResistance = "meanPuckResistance"
        public static let resistanceSlopePerSec = "resistanceSlopePerSec"
        public static let transientChannelSpikeCount = "transientChannelSpikeCount"
        public static let peakChannelSpikeSeconds = "peakChannelSpikeSeconds"
        public static let steadyStateTempMeanC = "steadyStateTempMeanC"
        public static let steadyStateTempDriftC = "steadyStateTempDriftC"
        public static let estimatedStageTransitions = "estimatedStageTransitions"
        public static let hasScaleNetBeverageEvidence = "hasScaleNetBeverageEvidence"
        public static let effectiveSampleCount = "effectiveSampleCount"
        public static let caveat = "caveat"
    }

    public static let defaultCaveat =
        "Computed from Savitzky-Golay smoothed 0x80 0.1-step telemetry within effective zone (P>=1.5 bar, Q_in>=0.3 mL/s); machinePlusPuckRetentionMl reflects machine plumbing + puck retention trend; stage transitions are software water-threshold estimates."

    /// Time of first sustained net beverage weight `>= 0.5 g` within a single `beverageSegmentId`; `nil` without scale net-weight evidence.
    public let firstDripSeconds: Double?
    /// `max(V_in) - finalNetBeverageG` representing total machine-plumbing + puck retention trend; `nil` without scale net-weight evidence.
    public let machinePlusPuckRetentionMl: Double?
    /// Mean puck resistance `P / Q_in` (`bar / (mL/s)`) across the effective extraction zone.
    public let meanPuckResistance: Double?
    /// Steady-state linear slope of puck resistance (`bar / (mL/s) / s`), indicating erosion vs. fines migration.
    public let resistanceSlopePerSec: Double?
    /// Number of distinct positive `dC/dt` transient channeling spike clusters detected inside the effective zone.
    public let transientChannelSpikeCount: Int
    /// Timestamp (seconds) of the strongest detected transient channeling spike; `nil` when count is 0.
    public let peakChannelSpikeSeconds: Double?
    /// Mean temperature-compensated brew temperature (`°C`) across the effective extraction zone.
    public let steadyStateTempMeanC: Double?
    /// Signed steady-state brew temperature drift (`°C`, positive = rising, negative = cooling) across the effective zone.
    public let steadyStateTempDriftC: Double?
    /// Software-estimated stage intervals derived from `waterTenthsMl` and active curve water thresholds.
    public let estimatedStageTransitions: [EstimatedStageTransition]
    /// True only when the shot contains confirmed or estimated net beverage weight sidecar readings.
    public let hasScaleNetBeverageEvidence: Bool
    /// Number of samples that passed the effective-zone gate (`P >= 1.5 bar && Q_in >= 0.3 mL/s`).
    public let effectiveSampleCount: Int
    /// Concise methodology caveat reminding UI/AI not to over-interpret 0.1-step sensor quantization or retention scope.
    public let caveat: String

    public init(
        firstDripSeconds: Double?,
        machinePlusPuckRetentionMl: Double?,
        meanPuckResistance: Double?,
        resistanceSlopePerSec: Double?,
        transientChannelSpikeCount: Int,
        peakChannelSpikeSeconds: Double?,
        steadyStateTempMeanC: Double?,
        steadyStateTempDriftC: Double?,
        estimatedStageTransitions: [EstimatedStageTransition],
        hasScaleNetBeverageEvidence: Bool,
        effectiveSampleCount: Int,
        caveat: String = ShotPhysicsSummary.defaultCaveat
    ) {
        self.firstDripSeconds = firstDripSeconds
        self.machinePlusPuckRetentionMl = machinePlusPuckRetentionMl
        self.meanPuckResistance = meanPuckResistance
        self.resistanceSlopePerSec = resistanceSlopePerSec
        self.transientChannelSpikeCount = transientChannelSpikeCount
        self.peakChannelSpikeSeconds = peakChannelSpikeSeconds
        self.steadyStateTempMeanC = steadyStateTempMeanC
        self.steadyStateTempDriftC = steadyStateTempDriftC
        self.estimatedStageTransitions = estimatedStageTransitions
        self.hasScaleNetBeverageEvidence = hasScaleNetBeverageEvidence
        self.effectiveSampleCount = effectiveSampleCount
        self.caveat = caveat
    }
}

/// Complete pure-function output of `ShotPhysicsDiagnostics.analyze`.
public struct ShotPhysicsAnalysis: Equatable, Sendable {
    public let summary: ShotPhysicsSummary
    public let series: [ShotPhysicsSeriesPoint]

    public init(summary: ShotPhysicsSummary, series: [ShotPhysicsSeriesPoint]) {
        self.summary = summary
        self.series = series
    }
}

// MARK: - Pure-Function Physics Diagnostics Engine

/// Pure-function espresso puck physics diagnostic engine for HOYI `0x80` telemetry (`0.1 bar` / `0.1 mL/s`, ~10 Hz).
///
/// Guarantees:
/// - Never mutates persisted `ShotPoint` or raw TSV samples.
/// - Applies centered zero-phase Savitzky-Golay smoothing per continuous brewing segment before ratios or derivatives.
/// - Strictly gates resistance (`P / Q_in`), conductance (`Q_in / P`), and `dC/dt` to the effective main extraction zone
///   (`P >= 1.5 bar && Q_in >= 0.3 mL/s`) with finite clamping to eliminate divide-by-zero blowups.
/// - Never fabricates `firstDripSeconds` or `machinePlusPuckRetentionMl` without net beverage weight evidence,
///   and never interpolates or chains continuity across `beverageSegmentId` boundaries.
public enum ShotPhysicsDiagnostics {
    public static let effectiveMinPressureBar: Double = 1.5
    public static let effectiveMinFlowMlPerSec: Double = 0.3
    public static let maxPuckResistanceBarPerMlS: Double = 30.0
    public static let maxConductanceMlSPerBar: Double = 10.0
    public static let continuousGapMaxMs: Int64 = 1_500
    public static let firstDripThresholdHundredthsGram: Int = 50 // 0.50 g
    public static let firstDripMinConsecutivePoints: Int = 2
    public static let derivativeHalfWindowMs: Int64 = 350
    public static let channelSpikeMinDerivative: Double = 0.12
    public static let channelSpikeMaxAdaptiveThreshold: Double = 0.35
    public static let channelSpikeMaxPressureRiseRate: Double = 1.2
    public static let channelSpikeMinSeparationMs: Int64 = 1_500
    public static let minValidTemperatureC: Double = 40.0

    public static func analyze(
        points: [ShotPoint],
        curve: ShotPhysicsCurveReference? = nil
    ) -> ShotPhysicsAnalysis {
        let sorted = normalizePoints(points)
        guard !sorted.isEmpty else {
            return ShotPhysicsAnalysis(
                summary: ShotPhysicsSummary(
                    firstDripSeconds: nil,
                    machinePlusPuckRetentionMl: nil,
                    meanPuckResistance: nil,
                    resistanceSlopePerSec: nil,
                    transientChannelSpikeCount: 0,
                    peakChannelSpikeSeconds: nil,
                    steadyStateTempMeanC: nil,
                    steadyStateTempDriftC: nil,
                    estimatedStageTransitions: [],
                    hasScaleNetBeverageEvidence: false,
                    effectiveSampleCount: 0
                ),
                series: []
            )
        }

        // 1. Centered zero-phase Savitzky-Golay smoothing per continuous brewing segment.
        var smoothedP = sorted.map { max(0.0, Double($0.pressureTenthsBar) / 10.0) }
        var smoothedQ = sorted.map { max(0.0, Double($0.machineFlowTenthsMlPerSecond) / 10.0) }

        let brewingRuns = contiguousBrewingRuns(in: sorted)
        for run in brewingRuns {
            let rawP = run.map { max(0.0, Double(sorted[$0].pressureTenthsBar) / 10.0) }
            let rawQ = run.map { max(0.0, Double(sorted[$0].machineFlowTenthsMlPerSecond) / 10.0) }
            let smoothP = savitzkyGolaySmooth(rawP)
            let smoothQ = savitzkyGolaySmooth(rawQ)
            for (offset, idx) in run.enumerated() {
                smoothedP[idx] = smoothP[offset]
                smoothedQ[idx] = smoothQ[offset]
            }
        }

        // 2. Effective-zone gating and finite clamped resistance / conductance calculation.
        var inEffective = Array(repeating: false, count: sorted.count)
        var resistance = Array<Double?>(repeating: nil, count: sorted.count)
        var conductance = Array<Double?>(repeating: nil, count: sorted.count)

        for idx in sorted.indices {
            guard sorted[idx].brewing != false else { continue }
            // Enforce integer raw sensor gate first (prevents smoothing bleed from low-flow/low-pressure frames)
            // and apply an IEEE-754 epsilon on the smoothed gate so exact 1.5 bar / 0.3 mL/s plateaus never fail.
            guard sorted[idx].pressureTenthsBar >= 15,
                  sorted[idx].machineFlowTenthsMlPerSecond >= 3 else { continue }
            let p = smoothedP[idx]
            let q = smoothedQ[idx]
            guard p >= effectiveMinPressureBar - 1e-9,
                  q >= effectiveMinFlowMlPerSec - 1e-9 else { continue }
            inEffective[idx] = true
            let r = min(max(p / q, 0.0), maxPuckResistanceBarPerMlS)
            let c = min(max(q / p, 0.0), maxConductanceMlSPerBar)
            resistance[idx] = r.isFinite ? r : nil
            conductance[idx] = c.isFinite ? c : nil
        }

        // 3. Local OLS dC/dt and dP/dt inside continuous effective-zone sub-segments.
        var dCDt = Array<Double?>(repeating: nil, count: sorted.count)
        var dPDt = Array<Double?>(repeating: nil, count: sorted.count)

        let effectiveRuns = contiguousEffectiveRuns(in: sorted, inEffective: inEffective)
        for run in effectiveRuns where run.count >= 2 {
            for pos in run.indices {
                let centerIdx = run[pos]
                let centerMs = sorted[centerIdx].elapsedMs

                var windowIndices: [Int] = []
                for candidatePos in run.indices {
                    let cIdx = run[candidatePos]
                    if abs(sorted[cIdx].elapsedMs - centerMs) <= derivativeHalfWindowMs {
                        windowIndices.append(cIdx)
                    }
                }
                if windowIndices.count < 3 {
                    let lo = max(0, pos - 1)
                    let hi = min(run.count - 1, pos + 1)
                    windowIndices = Array(run[lo...hi])
                }

                let tSec = windowIndices.map { Double(sorted[$0].elapsedMs) / 1_000.0 }
                guard let tFirst = tSec.first, let tLast = tSec.last, (tLast - tFirst) >= 0.05 else {
                    continue
                }
                let cVals = windowIndices.compactMap { conductance[$0] }
                if cVals.count == windowIndices.count {
                    dCDt[centerIdx] = olsSlope(xs: tSec, ys: cVals)
                }
                let pVals = windowIndices.map { smoothedP[$0] }
                dPDt[centerIdx] = olsSlope(xs: tSec, ys: pVals)
            }
        }

        // 4. Transient positive dC/dt channeling spike detection (rejecting active pump pressure ramp-up).
        let (spikeIndices, peakSpikeSeconds) = detectChannelSpikes(
            sorted: sorted,
            dCDt: dCDt,
            dPDt: dPDt
        )
        let spikeSet = Set(spikeIndices)

        // 5. Build time-aligned series points.
        var series: [ShotPhysicsSeriesPoint] = []
        series.reserveCapacity(sorted.count)
        for idx in sorted.indices {
            series.append(
                ShotPhysicsSeriesPoint(
                    elapsedMs: sorted[idx].elapsedMs,
                    smoothedPressureBar: smoothedP[idx],
                    smoothedWaterFlowMlPerSec: smoothedQ[idx],
                    inEffectiveZone: inEffective[idx],
                    puckResistanceBarPerMlS: resistance[idx],
                    conductanceMlSPerBar: conductance[idx],
                    conductanceDerivative: dCDt[idx],
                    isChannelSpike: spikeSet.contains(idx)
                )
            )
        }

        // 6. Scale-backed net beverage metrics (nil without scale evidence; strictly no cross-segment interpolation).
        let hasNetBeverage = sorted.contains { $0.beverageHundredthsGram != nil && $0.beverageSource != nil }
        let firstDrip = computeFirstDripSeconds(sorted: sorted)
        let retentionMl = computeMachinePlusPuckRetentionMl(sorted: sorted, hasNetBeverage: hasNetBeverage)

        // 7. Effective-zone steady-state resistance & temperature metrics.
        let effectiveIndices = sorted.indices.filter { inEffective[$0] }
        let meanR: Double? = {
            let vals = effectiveIndices.compactMap { resistance[$0] }
            guard !vals.isEmpty else { return nil }
            return vals.reduce(0.0, +) / Double(vals.count)
        }()

        let resistanceSlope: Double? = computeSteadyStateResistanceSlope(
            sorted: sorted,
            effectiveIndices: effectiveIndices,
            resistance: resistance
        )

        let (tempMean, tempDrift) = computeSteadyStateTemperature(
            sorted: sorted,
            effectiveIndices: effectiveIndices
        )

        // 8. Software water-threshold stage transition estimates (optional curve reference).
        let stageTransitions = computeEstimatedStageTransitions(
            sorted: sorted,
            curve: curve
        )

        let summary = ShotPhysicsSummary(
            firstDripSeconds: firstDrip,
            machinePlusPuckRetentionMl: retentionMl,
            meanPuckResistance: meanR,
            resistanceSlopePerSec: resistanceSlope,
            transientChannelSpikeCount: spikeIndices.count,
            peakChannelSpikeSeconds: peakSpikeSeconds,
            steadyStateTempMeanC: tempMean,
            steadyStateTempDriftC: tempDrift,
            estimatedStageTransitions: stageTransitions,
            hasScaleNetBeverageEvidence: hasNetBeverage,
            effectiveSampleCount: effectiveIndices.count
        )

        return ShotPhysicsAnalysis(summary: summary, series: series)
    }

    // MARK: - Internal Helpers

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
        for p in points.sorted(by: { $0.elapsedMs < $1.elapsedMs }) where p.elapsedMs >= 0 {
            if let last = dedup.last, last.elapsedMs == p.elapsedMs {
                dedup[dedup.count - 1] = p
            } else {
                dedup.append(p)
            }
        }
        return dedup
    }

    private static func contiguousBrewingRuns(in sorted: [ShotPoint]) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        var prevMs: Int64?

        for idx in sorted.indices {
            let p = sorted[idx]
            guard p.brewing != false else {
                if !current.isEmpty {
                    runs.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                prevMs = nil
                continue
            }
            if let prior = prevMs, p.elapsedMs - prior > continuousGapMaxMs {
                if !current.isEmpty {
                    runs.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            }
            current.append(idx)
            prevMs = p.elapsedMs
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    private static func contiguousEffectiveRuns(
        in sorted: [ShotPoint],
        inEffective: [Bool]
    ) -> [[Int]] {
        var runs: [[Int]] = []
        var current: [Int] = []
        var prevMs: Int64?

        for idx in sorted.indices {
            guard inEffective[idx] else {
                if !current.isEmpty {
                    runs.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                prevMs = nil
                continue
            }
            let ms = sorted[idx].elapsedMs
            if let prior = prevMs, ms - prior > continuousGapMaxMs {
                if !current.isEmpty {
                    runs.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            }
            current.append(idx)
            prevMs = ms
        }
        if !current.isEmpty {
            runs.append(current)
        }
        return runs
    }

    /// Zero-phase centered quadratic Savitzky-Golay filter with reflected boundary padding.
    static func savitzkyGolaySmooth(_ values: [Double]) -> [Double] {
        let n = values.count
        guard n >= 3 else {
            return values.map { max(0.0, $0) }
        }

        let weights: [Double]
        let norm: Double
        if n >= 7 {
            weights = [-2, 3, 6, 7, 6, 3, -2]
            norm = 21.0
        } else if n >= 5 {
            weights = [-3, 12, 17, 12, -3]
            norm = 35.0
        } else {
            weights = [1, 2, 1]
            norm = 4.0
        }
        let half = weights.count / 2

        func reflected(_ index: Int) -> Double {
            if index < 0 {
                return values[min(-index, n - 1)]
            }
            if index >= n {
                return values[max(0, 2 * (n - 1) - index)]
            }
            return values[index]
        }

        var result = Array(repeating: 0.0, count: n)
        for i in 0..<n {
            var acc = 0.0
            for k in -half...half {
                acc += weights[k + half] * reflected(i + k)
            }
            let smoothed = acc / norm
            result[i] = smoothed.isFinite ? max(0.0, smoothed) : max(0.0, values[i])
        }
        return result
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

    private static func detectChannelSpikes(
        sorted: [ShotPoint],
        dCDt: [Double?],
        dPDt: [Double?]
    ) -> (indices: [Int], peakSeconds: Double?) {
        // Gather valid non-ramp-up |dC/dt| values to estimate baseline quantization jitter.
        var candidateIndices: [Int] = []
        var absDerivs: [Double] = []
        for idx in sorted.indices {
            guard let dc = dCDt[idx], dc.isFinite else { continue }
            let dp = dPDt[idx] ?? 0.0
            // Active pump pressure ramp-up (e.g. pre-infusion -> 9 bar) is not puck channeling.
            guard dp <= channelSpikeMaxPressureRiseRate else { continue }
            candidateIndices.append(idx)
            absDerivs.append(abs(dc))
        }
        guard !candidateIndices.isEmpty else { return ([], nil) }

        absDerivs.sort()
        let lowerCount = max(1, (absDerivs.count * 3) / 4)
        let baselineSlice = absDerivs.prefix(lowerCount)
        let medAbs = baselineSlice[baselineSlice.startIndex + baselineSlice.count / 2]
        let robustSigma = 1.4826 * medAbs
        let threshold = max(
            channelSpikeMinDerivative,
            min(channelSpikeMaxAdaptiveThreshold, 3.5 * robustSigma)
        )

        // Cluster adjacent above-threshold points within `channelSpikeMinSeparationMs` into distinct events.
        var spikePeakIndices: [Int] = []
        var activeClusterPeakIdx: Int?
        var activeClusterPeakVal: Double = -.infinity
        var activeClusterLastMs: Int64 = 0

        for idx in candidateIndices {
            guard let dc = dCDt[idx], dc >= threshold else { continue }
            let ms = sorted[idx].elapsedMs
            if let currentPeak = activeClusterPeakIdx {
                if ms - activeClusterLastMs <= channelSpikeMinSeparationMs {
                    activeClusterLastMs = ms
                    if dc > activeClusterPeakVal {
                        activeClusterPeakVal = dc
                        activeClusterPeakIdx = idx
                    }
                } else {
                    spikePeakIndices.append(currentPeak)
                    activeClusterPeakIdx = idx
                    activeClusterPeakVal = dc
                    activeClusterLastMs = ms
                }
            } else {
                activeClusterPeakIdx = idx
                activeClusterPeakVal = dc
                activeClusterLastMs = ms
            }
        }
        if let finalPeak = activeClusterPeakIdx {
            spikePeakIndices.append(finalPeak)
        }

        let strongestIdx = spikePeakIndices.max { lhs, rhs in
            (dCDt[lhs] ?? -.infinity) < (dCDt[rhs] ?? -.infinity)
        }
        let peakSeconds = strongestIdx.map { Double(sorted[$0].elapsedMs) / 1_000.0 }
        return (spikePeakIndices, peakSeconds)
    }

    private static func computeFirstDripSeconds(sorted: [ShotPoint]) -> Double? {
        var activeSegmentId: Int?
        var prevMs: Int64?
        var runStartMs: Int64?
        var runCount = 0

        for point in sorted {
            guard let netG = point.beverageHundredthsGram,
                  point.beverageSource != nil else {
                activeSegmentId = nil
                prevMs = nil
                runStartMs = nil
                runCount = 0
                continue
            }

            let segmentBroken = activeSegmentId != nil && point.beverageSegmentId != activeSegmentId
            let gapBroken = prevMs.map { point.elapsedMs - $0 > continuousGapMaxMs } ?? false
            if segmentBroken || gapBroken {
                runStartMs = nil
                runCount = 0
            }

            activeSegmentId = point.beverageSegmentId
            prevMs = point.elapsedMs

            if netG >= firstDripThresholdHundredthsGram {
                if runCount == 0 {
                    runStartMs = point.elapsedMs
                }
                runCount += 1
                if runCount >= firstDripMinConsecutivePoints, let startMs = runStartMs {
                    return Double(startMs) / 1_000.0
                }
            } else {
                runStartMs = nil
                runCount = 0
            }
        }
        return nil
    }

    private static func computeMachinePlusPuckRetentionMl(
        sorted: [ShotPoint],
        hasNetBeverage: Bool
    ) -> Double? {
        guard hasNetBeverage else { return nil }
        let maxWaterTenths = sorted.map(\.waterTenthsMl).max() ?? 0
        guard maxWaterTenths > 0 else { return nil }
        guard let lastNetPoint = sorted.last(where: { $0.beverageHundredthsGram != nil && $0.beverageSource != nil }),
              let finalNetHundredths = lastNetPoint.beverageHundredthsGram else {
            return nil
        }
        let maxWaterMl = Double(maxWaterTenths) / 10.0
        let finalNetG = max(0.0, Double(finalNetHundredths) / 100.0)
        return max(0.0, maxWaterMl - finalNetG)
    }

    private static func computeSteadyStateResistanceSlope(
        sorted: [ShotPoint],
        effectiveIndices: [Int],
        resistance: [Double?]
    ) -> Double? {
        guard effectiveIndices.count >= 3 else { return nil }
        let slice: ArraySlice<Int>
        if effectiveIndices.count >= 6 {
            let startDrop = Int(Double(effectiveIndices.count) * 0.15)
            let endDrop = Int(Double(effectiveIndices.count) * 0.10)
            let lower = min(startDrop, effectiveIndices.count - 3)
            let upper = max(lower + 3, effectiveIndices.count - endDrop)
            slice = effectiveIndices[lower..<upper]
        } else {
            slice = effectiveIndices[...]
        }
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(slice.count)
        ys.reserveCapacity(slice.count)
        for idx in slice {
            guard let r = resistance[idx] else { continue }
            xs.append(Double(sorted[idx].elapsedMs) / 1_000.0)
            ys.append(r)
        }
        guard xs.count >= 3, let first = xs.first, let last = xs.last, (last - first) >= 1.0 else {
            return nil
        }
        return olsSlope(xs: xs, ys: ys)
    }

    private static func computeSteadyStateTemperature(
        sorted: [ShotPoint],
        effectiveIndices: [Int]
    ) -> (meanC: Double?, driftC: Double?) {
        var xs: [Double] = []
        var ys: [Double] = []
        xs.reserveCapacity(effectiveIndices.count)
        ys.reserveCapacity(effectiveIndices.count)

        for idx in effectiveIndices {
            let tempC = Double(sorted[idx].displayTemperatureHundredthsC) / 100.0
            guard tempC.isFinite, tempC >= minValidTemperatureC else { continue }
            xs.append(Double(sorted[idx].elapsedMs) / 1_000.0)
            ys.append(tempC)
        }
        guard !ys.isEmpty else { return (nil, nil) }
        let meanC = ys.reduce(0.0, +) / Double(ys.count)

        let driftC: Double?
        if xs.count >= 3, let firstX = xs.first, let lastX = xs.last, (lastX - firstX) >= 1.0,
           let slope = olsSlope(xs: xs, ys: ys)
        {
            driftC = slope * (lastX - firstX)
        } else if ys.count >= 2, let firstY = ys.first, let lastY = ys.last {
            driftC = lastY - firstY
        } else {
            driftC = nil
        }
        return (meanC, driftC)
    }

    private static func computeEstimatedStageTransitions(
        sorted: [ShotPoint],
        curve: ShotPhysicsCurveReference?
    ) -> [EstimatedStageTransition] {
        guard let curve, !curve.stages.isEmpty else { return [] }
        let activePoints = sorted.filter { $0.brewing != false }
        guard !activePoints.isEmpty else { return [] }

        var buckets: [[ShotPoint]] = Array(repeating: [], count: curve.stages.count)
        var currentStagePos = 0
        var maxWaterSeenMl = 0.0

        for point in activePoints {
            let waterMl = max(0.0, Double(point.waterTenthsMl) / 10.0)
            // Keep monotonic progress if a reset did not occur; ignore minor meter jitter.
            let monotonicWaterMl = max(maxWaterSeenMl, waterMl)
            maxWaterSeenMl = monotonicWaterMl

            while currentStagePos < curve.stages.count - 1 {
                let threshold = curve.stages[currentStagePos].cumulativeWaterThresholdMl
                if threshold > 0 && monotonicWaterMl > threshold + 1e-6 {
                    currentStagePos += 1
                } else {
                    break
                }
            }
            buckets[currentStagePos].append(point)
        }

        var transitions: [EstimatedStageTransition] = []
        transitions.reserveCapacity(curve.stages.count)

        for (idx, stage) in curve.stages.enumerated() {
            let pts = buckets[idx]
            guard let first = pts.first, let last = pts.last else { continue }
            let meanP = pts.map { Double($0.pressureTenthsBar) / 10.0 }.reduce(0.0, +) / Double(pts.count)
            let meanQ = pts.map { max(0.0, Double($0.machineFlowTenthsMlPerSecond) / 10.0) }.reduce(0.0, +) / Double(pts.count)
            let validTemps = pts.map { Double($0.displayTemperatureHundredthsC) / 100.0 }.filter { $0 >= minValidTemperatureC }
            let meanT = validTemps.isEmpty ? nil : validTemps.reduce(0.0, +) / Double(validTemps.count)

            transitions.append(
                EstimatedStageTransition(
                    stageIndex: stage.stageIndex,
                    controlMode: stage.controlMode,
                    targetValue: stage.targetValue,
                    thresholdWaterMl: stage.cumulativeWaterThresholdMl,
                    startSeconds: Double(first.elapsedMs) / 1_000.0,
                    endSeconds: Double(last.elapsedMs) / 1_000.0,
                    meanPressureBar: meanP,
                    meanWaterFlowMlPerSec: meanQ,
                    meanTemperatureC: meanT,
                    sampleCount: pts.count
                )
            )
        }
        return transitions
    }
}
