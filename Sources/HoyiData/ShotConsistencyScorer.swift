import Foundation

// MARK: - Consistency Baseline & Report Models

/// Provenance of the baseline used to compute a single-shot or dual-shot consistency score.
public enum ConsistencyBaselineKind: String, Codable, Equatable, Hashable, Sendable {
    /// Compared against an explicitly user-pinned Ghost shot on the exact same `curveId`.
    case pinnedGhost
    /// Compared against the feature-wise median of up to 5 recent ended shots on the same `curveId`
    /// (preferring the same `beanId` when available, otherwise cross-bean same-curve peers).
    case recentCurveMedian
    /// Direct A-vs-B comparison inside Dual-Shot Comparison.
    case comparisonShot
    /// Cold-start / insufficient valid same-curve peers (`< 1`); score is honestly `nil`.
    case insufficientBaseline
}

/// Single weighted drift attribution factor (`0...100`) contributing to `ShotConsistencyReport`.
public struct ConsistencyFactorScore: Equatable, Hashable, Codable, Identifiable, Sendable {
    public enum FactorID {
        public static let preinfusion = "preinfusion"
        public static let peakPressure = "peak_pressure"
        public static let resistanceStability = "resistance_stability"
        public static let finishFlowAndTime = "finish_flow_and_time"
    }

    public let id: String
    public let score: Int
    public let deltaValue: Double?
    public let unit: String
    public let summaryZh: String
    public let summaryEn: String

    public init(
        id: String,
        score: Int,
        deltaValue: Double?,
        unit: String,
        summaryZh: String,
        summaryEn: String
    ) {
        self.id = id
        self.score = min(100, max(0, score))
        if let raw = deltaValue, raw.isFinite {
            self.deltaValue = raw == -0.0 ? 0.0 : raw
        } else {
            self.deltaValue = nil
        }
        self.unit = unit
        self.summaryZh = summaryZh
        self.summaryEn = summaryEn
    }

    public func summary(localeIsZh: Bool) -> String {
        localeIsZh ? summaryZh : summaryEn
    }

    public func title(localeIsZh: Bool) -> String {
        switch id {
        case FactorID.preinfusion:
            return localeIsZh ? "预浸泡" : "Pre-infusion"
        case FactorID.peakPressure:
            return localeIsZh ? "峰值压力" : "Peak Pressure"
        case FactorID.resistanceStability:
            return localeIsZh ? "阻力稳定度" : "Resistance Stability"
        case FactorID.finishFlowAndTime:
            return localeIsZh ? "收液流速与耗时" : "Finish Flow & Time"
        default:
            return id
        }
    }
}

/// Authoritative single-shot or dual-shot consistency report shared 1:1 across UI,
/// `DomainReadOnlyQuery`, HOYI.AI, and Open MCP.
public struct ShotConsistencyReport: Equatable, Hashable, Codable, Sendable {
    /// Canonical JSON keys guaranteed 1:1 between `ShotConsistencyReport`,
    /// `DomainReadOnlyQuery`, `AiPromptTemplates`, and Open MCP responses.
    public enum JSONKey {
        public static let consistencyReport = "consistencyReport"
        public static let score = "score"
        public static let baselineKind = "baselineKind"
        public static let baselineShotIds = "baselineShotIds"
        public static let baselineSampleCount = "baselineSampleCount"
        public static let baselineLabelZh = "baselineLabelZh"
        public static let baselineLabelEn = "baselineLabelEn"
        public static let factors = "factors"
        public static let factorId = "id"
        public static let factorScore = "score"
        public static let factorDeltaValue = "deltaValue"
        public static let factorUnit = "unit"
        public static let factorSummaryZh = "summaryZh"
        public static let factorSummaryEn = "summaryEn"
        public static let insufficientBaselineValue = ConsistencyBaselineKind.insufficientBaseline.rawValue
    }

    /// Overall weighted consistency score (`0...100`), strictly `nil` when `baselineKind == .insufficientBaseline`.
    public let score: Int?
    public let baselineKind: ConsistencyBaselineKind
    public let baselineShotIds: [String]
    public let baselineSampleCount: Int
    public let baselineLabelZh: String
    public let baselineLabelEn: String
    public let factors: [ConsistencyFactorScore]

    public var isScored: Bool {
        score != nil && baselineKind != .insufficientBaseline
    }

    public func baselineLabel(localeIsZh: Bool) -> String {
        localeIsZh ? baselineLabelZh : baselineLabelEn
    }

    public init(
        score: Int?,
        baselineKind: ConsistencyBaselineKind,
        baselineShotIds: [String],
        baselineSampleCount: Int,
        baselineLabelZh: String,
        baselineLabelEn: String,
        factors: [ConsistencyFactorScore]
    ) {
        if baselineKind == .insufficientBaseline {
            self.score = nil
            self.baselineKind = .insufficientBaseline
            self.baselineShotIds = []
            self.baselineSampleCount = 0
            self.baselineLabelZh = baselineLabelZh
            self.baselineLabelEn = baselineLabelEn
            self.factors = []
        } else {
            self.score = score.map { min(100, max(0, $0)) }
            self.baselineKind = baselineKind
            self.baselineShotIds = baselineShotIds
            self.baselineSampleCount = max(0, baselineSampleCount)
            self.baselineLabelZh = baselineLabelZh
            self.baselineLabelEn = baselineLabelEn
            self.factors = factors
        }
    }

    public static func insufficientBaseline() -> ShotConsistencyReport {
        ShotConsistencyReport(
            score: nil,
            baselineKind: .insufficientBaseline,
            baselineShotIds: [],
            baselineSampleCount: 0,
            baselineLabelZh: "待建立基准",
            baselineLabelEn: "Baseline needed",
            factors: []
        )
    }
}

/// Pure-value input representing one recorded shot for consistency evaluation.
public struct ConsistencyShotInput: Equatable, Sendable {
    public let id: String
    public let curveId: String
    public let beanId: String?
    public let startedAtMs: Int64
    public let elapsedMs: Int64?
    public let status: ShotStatus
    public let points: [ShotPoint]
    public let analysis: ShotPhysicsAnalysis?
    public let finalWeightHundredthsGram: Int?

    public init(
        id: String,
        curveId: String,
        beanId: String? = nil,
        startedAtMs: Int64 = 0,
        elapsedMs: Int64? = nil,
        status: ShotStatus = .ended,
        points: [ShotPoint],
        analysis: ShotPhysicsAnalysis? = nil,
        finalWeightHundredthsGram: Int? = nil
    ) {
        self.id = id
        self.curveId = curveId
        self.beanId = beanId
        self.startedAtMs = startedAtMs
        self.elapsedMs = elapsedMs
        self.status = status
        self.points = points
        self.analysis = analysis
        self.finalWeightHundredthsGram = finalWeightHundredthsGram
    }

    public init(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        beanId: String? = nil,
        notes: BrewJournalNotes? = nil,
        analysis: ShotPhysicsAnalysis? = nil
    ) {
        self.init(
            id: entry.id,
            curveId: entry.curveId,
            beanId: beanId ?? notes?.beanId,
            startedAtMs: entry.startedAtMs,
            elapsedMs: entry.elapsedMs,
            status: entry.status,
            points: points,
            analysis: analysis,
            finalWeightHundredthsGram: entry.weightHundredthsGram
        )
    }
}

// MARK: - Pure-Function Consistency Scoring Engine

/// Deterministic pure-function shot consistency scorer.
///
/// Guarantees:
/// - Never includes `target.id` in its own baseline (neither as pinned Ghost nor in recent median).
/// - Uses `pinnedGhostShotId` ONLY when it matches `target.curveId`, has `status == .ended`, and valid samples.
/// - Otherwise selects up to 5 recent ended valid shots on `target.curveId` (preferring same `beanId`,
///   falling back to cross-bean same-curve peers) and computes feature-wise medians.
/// - Never fabricates a score when fewer than 1 valid baseline shot exists (`.insufficientBaseline`, `score == nil`).
/// - Never fabricates first-drip or net beverage weight without verified scale sidecar evidence.
public enum ShotConsistencyScorer {
    public static let preinfusionWeight: Double = 0.20
    public static let peakPressureWeight: Double = 0.25
    public static let resistanceStabilityWeight: Double = 0.30
    public static let finishFlowAndTimeWeight: Double = 0.25
    public static let maxRecentBaselineCount: Int = 5

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let preinfusionWaterWindowMs: Int64 = 8_000
    private static let pressureBuildThresholdTenthsBar: Int = 20 // 2.0 bar

    /// Scores a single shot against the highest-priority valid baseline:
    /// 1) Same-curve ended valid pinned Ghost shot (`pinnedGhostShotId != target.id`)
    /// 2) Median of up to 5 recent ended valid shots on the same curve (same `beanId` preferred, cross-bean fallback)
    /// 3) Honest `.insufficientBaseline` (`score == nil`, `factors == []`) when `< 1` valid peers exist.
    public static func scoreSingle(
        target: ConsistencyShotInput,
        historyCandidates: [ConsistencyShotInput],
        pinnedGhostShotId: String?
    ) -> ShotConsistencyReport {
        guard let targetId = normalizedNonEmpty(target.id),
              let targetCurveId = normalizedNonEmpty(target.curveId),
              let targetFeatures = extractFeaturesIfValid(from: target) else {
            return .insufficientBaseline()
        }

        // Collect valid ended same-curve peers strictly excluding `target.id`.
        var peersById: [String: (input: ConsistencyShotInput, features: ShotFeatures)] = [:]
        for candidate in historyCandidates {
            guard candidate.status == .ended,
                  let candidateId = normalizedNonEmpty(candidate.id),
                  candidateId != targetId,
                  normalizedNonEmpty(candidate.curveId) == targetCurveId,
                  let features = extractFeaturesIfValid(from: candidate) else {
                continue
            }
            if let existing = peersById[candidateId] {
                if candidate.startedAtMs > existing.input.startedAtMs
                    || (candidate.startedAtMs == existing.input.startedAtMs
                        && candidate.points.count > existing.input.points.count) {
                    peersById[candidateId] = (candidate, features)
                }
            } else {
                peersById[candidateId] = (candidate, features)
            }
        }

        guard !peersById.isEmpty else {
            return .insufficientBaseline()
        }

        // Tier 1: Pinned Ghost on the exact same curve, ended, valid, and not self.
        if let pinnedId = normalizedNonEmpty(pinnedGhostShotId),
           pinnedId != targetId,
           let ghostPeer = peersById[pinnedId] {
            let baseline = aggregateMedian(from: [ghostPeer.features])
            return buildScoredReport(
                target: targetFeatures,
                baseline: baseline,
                baselineKind: .pinnedGhost,
                baselineShotIds: [ghostPeer.input.id],
                baselineLabelZh: "已钉选 Ghost 标杆",
                baselineLabelEn: "Pinned Ghost benchmark"
            )
        }

        // Tier 2: Up to 5 recent ended valid same-curve peers (same bean preferred, cross-bean fallback).
        let sortedPeers = peersById.values.sorted { lhs, rhs in
            if lhs.input.startedAtMs != rhs.input.startedAtMs {
                return lhs.input.startedAtMs > rhs.input.startedAtMs
            }
            return lhs.input.id > rhs.input.id
        }

        let targetBeanId = normalizedNonEmpty(target.beanId)
        let selectedPeers: [(input: ConsistencyShotInput, features: ShotFeatures)]
        let matchedSameBean: Bool

        if let targetBeanId {
            let sameBeanPeers = sortedPeers.filter { normalizedNonEmpty($0.input.beanId) == targetBeanId }
            if !sameBeanPeers.isEmpty {
                selectedPeers = Array(sameBeanPeers.prefix(maxRecentBaselineCount))
                matchedSameBean = true
            } else {
                selectedPeers = Array(sortedPeers.prefix(maxRecentBaselineCount))
                matchedSameBean = false
            }
        } else {
            selectedPeers = Array(sortedPeers.prefix(maxRecentBaselineCount))
            matchedSameBean = false
        }

        guard !selectedPeers.isEmpty else {
            return .insufficientBaseline()
        }

        let count = selectedPeers.count
        let labelZh: String
        let labelEn: String
        if matchedSameBean {
            labelZh = count == 1 ? "同豆同曲线近 1 杯基准" : "同豆同曲线近 \(count) 杯中位"
            labelEn = count == 1 ? "Recent same-bean shot" : "Median of \(count) recent same-bean shots"
        } else {
            labelZh = count == 1 ? "同曲线近 1 杯基准" : "同曲线近 \(count) 杯中位"
            labelEn = count == 1 ? "Recent same-curve shot" : "Median of \(count) recent same-curve shots"
        }

        let baseline = aggregateMedian(from: selectedPeers.map(\.features))
        return buildScoredReport(
            target: targetFeatures,
            baseline: baseline,
            baselineKind: .recentCurveMedian,
            baselineShotIds: selectedPeers.map(\.input.id),
            baselineLabelZh: labelZh,
            baselineLabelEn: labelEn
        )
    }

    /// Directly scores `primary` against `reference` for Dual-Shot Comparison.
    /// Always returns `.comparisonShot` with 4 weighted factors and finite `0...100` scores.
    public static func scorePair(
        primary: ConsistencyShotInput,
        reference: ConsistencyShotInput
    ) -> ShotConsistencyReport {
        let primaryFeatures = extractFeatures(from: primary)
        let referenceFeatures = extractFeatures(from: reference)
        let baseline = aggregateMedian(from: [referenceFeatures])

        return buildScoredReport(
            target: primaryFeatures,
            baseline: baseline,
            baselineKind: .comparisonShot,
            baselineShotIds: [reference.id],
            baselineLabelZh: "对比杯基准",
            baselineLabelEn: "Comparison shot"
        )
    }

    // MARK: - Internal Feature Extraction & Scoring

    private struct ShotFeatures {
        let firstDripSec: Double?
        let pressureBuild2BarSec: Double?
        let waterAt8sMl: Double?
        let peakPressureBar: Double?
        let timeToPeakSec: Double?
        let meanResistance: Double?
        let resistanceSlopePerSec: Double?
        let channelSpikeCount: Double
        let tail30MeanFlowMlPerSec: Double?
        let totalDurationSec: Double
        let finalNetBeverageG: Double?
    }

    private static func normalizedNonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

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

    private static func hasValidSamples(_ normalizedPoints: [ShotPoint]) -> Bool {
        let activePoints = normalizedPoints.filter { $0.brewing != false }
        guard activePoints.count >= 2,
              let first = activePoints.first,
              let last = activePoints.last,
              last.elapsedMs > first.elapsedMs else {
            return false
        }
        return activePoints.contains {
            $0.pressureTenthsBar > 0 || $0.machineFlowTenthsMlPerSecond > 0 || $0.waterTenthsMl > 0
        }
    }

    private static func extractFeaturesIfValid(from input: ConsistencyShotInput) -> ShotFeatures? {
        let normalized = normalizePoints(input.points)
        guard hasValidSamples(normalized) else { return nil }
        return extractFeatures(from: input, normalizedPoints: normalized)
    }

    private static func extractFeatures(
        from input: ConsistencyShotInput,
        normalizedPoints prenormalized: [ShotPoint]? = nil
    ) -> ShotFeatures {
        let sorted = prenormalized ?? normalizePoints(input.points)
        let analysis = input.analysis ?? ShotPhysicsDiagnostics.analyze(points: sorted)
        let activePoints = sorted.filter { $0.brewing != false }
        let baseStartMs: Int64 = {
            guard let first = activePoints.first ?? sorted.first else { return 0 }
            return first.elapsedMs > 1_000 ? first.elapsedMs : 0
        }()

        // Total duration in seconds
        let totalDurationSec: Double
        if let entryElapsedMs = input.elapsedMs, entryElapsedMs > 0 {
            totalDurationSec = Double(entryElapsedMs) / 1_000.0
        } else if let last = activePoints.last ?? sorted.last {
            totalDurationSec = max(0.0, Double(last.elapsedMs - baseStartMs) / 1_000.0)
        } else {
            totalDurationSec = 0.0
        }

        // Pre-infusion: first drip (net beverage verified only) & 2.0 bar pressure-build fallback
        let firstDripSec: Double? = {
            guard let drip = analysis.summary.firstDripSeconds, drip.isFinite else { return nil }
            return max(0.0, drip - Double(baseStartMs) / 1_000.0)
        }()

        let pressureBuild2BarSec: Double? = activePoints
            .first { $0.pressureTenthsBar >= pressureBuildThresholdTenthsBar }
            .map { max(0.0, Double($0.elapsedMs - baseStartMs) / 1_000.0) }

        let waterAt8sMl: Double? = {
            let windowEndMs = baseStartMs + preinfusionWaterWindowMs
            let withinWindow = activePoints.filter { $0.elapsedMs <= windowEndMs }
            guard let maxTenths = withinWindow.map(\.waterTenthsMl).max() else { return nil }
            return max(0.0, Double(maxTenths) / 10.0)
        }()

        // Effective-zone peak pressure & time to peak
        let effectiveSeries = analysis.series.filter(\.inEffectiveZone)
        let peakPressureBar: Double?
        let timeToPeakSec: Double?
        if let peakPoint = effectiveSeries.max(by: { lhs, rhs in
            if lhs.smoothedPressureBar != rhs.smoothedPressureBar {
                return lhs.smoothedPressureBar < rhs.smoothedPressureBar
            }
            return lhs.elapsedMs > rhs.elapsedMs
        }) {
            peakPressureBar = peakPoint.smoothedPressureBar.isFinite ? peakPoint.smoothedPressureBar : nil
            timeToPeakSec = max(0.0, Double(peakPoint.elapsedMs - baseStartMs) / 1_000.0)
        } else if let rawPeak = activePoints.max(by: { lhs, rhs in
            if lhs.pressureTenthsBar != rhs.pressureTenthsBar {
                return lhs.pressureTenthsBar < rhs.pressureTenthsBar
            }
            return lhs.elapsedMs > rhs.elapsedMs
        }) {
            peakPressureBar = max(0.0, Double(rawPeak.pressureTenthsBar) / 10.0)
            timeToPeakSec = max(0.0, Double(rawPeak.elapsedMs - baseStartMs) / 1_000.0)
        } else {
            peakPressureBar = nil
            timeToPeakSec = nil
        }

        // Tail 30% mean flow inside effective zone (fallback to active points if no effective zone)
        let tail30MeanFlowMlPerSec: Double? = {
            if !effectiveSeries.isEmpty {
                let tailCount = max(1, Int(ceil(Double(effectiveSeries.count) * 0.30)))
                let tailSlice = effectiveSeries.suffix(tailCount)
                let sum = tailSlice.reduce(0.0) { $0 + max(0.0, $1.smoothedWaterFlowMlPerSec) }
                let mean = sum / Double(tailSlice.count)
                return mean.isFinite ? mean : nil
            }
            guard !activePoints.isEmpty else { return nil }
            let tailCount = max(1, Int(ceil(Double(activePoints.count) * 0.30)))
            let tailSlice = activePoints.suffix(tailCount)
            let sum = tailSlice.reduce(0.0) { $0 + max(0.0, Double($1.machineFlowTenthsMlPerSecond) / 10.0) }
            let mean = sum / Double(tailSlice.count)
            return mean.isFinite ? mean : nil
        }()

        // Final net beverage weight ONLY when verified scale net-beverage sidecar evidence exists
        let finalNetBeverageG: Double? = {
            guard analysis.summary.hasScaleNetBeverageEvidence,
                  let lastNetPoint = sorted.last(where: { $0.beverageHundredthsGram != nil && $0.beverageSource != nil }),
                  let netHundredths = lastNetPoint.beverageHundredthsGram else {
                return nil
            }
            return max(0.0, Double(netHundredths) / 100.0)
        }()

        return ShotFeatures(
            firstDripSec: firstDripSec,
            pressureBuild2BarSec: pressureBuild2BarSec,
            waterAt8sMl: waterAt8sMl,
            peakPressureBar: peakPressureBar,
            timeToPeakSec: timeToPeakSec,
            meanResistance: analysis.summary.meanPuckResistance,
            resistanceSlopePerSec: analysis.summary.resistanceSlopePerSec,
            channelSpikeCount: Double(max(0, analysis.summary.transientChannelSpikeCount)),
            tail30MeanFlowMlPerSec: tail30MeanFlowMlPerSec,
            totalDurationSec: totalDurationSec,
            finalNetBeverageG: finalNetBeverageG
        )
    }

    private static func aggregateMedian(from list: [ShotFeatures]) -> ShotFeatures {
        ShotFeatures(
            firstDripSec: median(list.compactMap(\.firstDripSec)),
            pressureBuild2BarSec: median(list.compactMap(\.pressureBuild2BarSec)),
            waterAt8sMl: median(list.compactMap(\.waterAt8sMl)),
            peakPressureBar: median(list.compactMap(\.peakPressureBar)),
            timeToPeakSec: median(list.compactMap(\.timeToPeakSec)),
            meanResistance: median(list.compactMap(\.meanResistance)),
            resistanceSlopePerSec: median(list.compactMap(\.resistanceSlopePerSec)),
            channelSpikeCount: median(list.map(\.channelSpikeCount)) ?? 0.0,
            tail30MeanFlowMlPerSec: median(list.compactMap(\.tail30MeanFlowMlPerSec)),
            totalDurationSec: median(list.map(\.totalDurationSec)) ?? 0.0,
            finalNetBeverageG: median(list.compactMap(\.finalNetBeverageG))
        )
    }

    private static func median(_ values: [Double]) -> Double? {
        let finite = values.filter(\.isFinite).sorted()
        guard !finite.isEmpty else { return nil }
        let mid = finite.count / 2
        if finite.count % 2 == 1 {
            return finite[mid]
        }
        return (finite[mid - 1] + finite[mid]) * 0.5
    }

    private static func buildScoredReport(
        target: ShotFeatures,
        baseline: ShotFeatures,
        baselineKind: ConsistencyBaselineKind,
        baselineShotIds: [String],
        baselineLabelZh: String,
        baselineLabelEn: String
    ) -> ShotConsistencyReport {
        let preFactor = scorePreinfusion(target: target, baseline: baseline)
        let peakFactor = scorePeakPressure(target: target, baseline: baseline)
        let resistanceFactor = scoreResistanceStability(target: target, baseline: baseline)
        let finishFactor = scoreFinishFlowAndTime(target: target, baseline: baseline)

        let weighted = preinfusionWeight * Double(preFactor.score)
            + peakPressureWeight * Double(peakFactor.score)
            + resistanceStabilityWeight * Double(resistanceFactor.score)
            + finishFlowAndTimeWeight * Double(finishFactor.score)
        let overall = clampScore(weighted)

        return ShotConsistencyReport(
            score: overall,
            baselineKind: baselineKind,
            baselineShotIds: baselineShotIds,
            baselineSampleCount: baselineShotIds.count,
            baselineLabelZh: baselineLabelZh,
            baselineLabelEn: baselineLabelEn,
            factors: [preFactor, peakFactor, resistanceFactor, finishFactor]
        )
    }

    // MARK: - 4 Weighted Factor Evaluators

    /// Weight 20%: first drip time (or 2.0 bar build time without scale) + first 8s cumulative water volume.
    private static func scorePreinfusion(
        target: ShotFeatures,
        baseline: ShotFeatures
    ) -> ConsistencyFactorScore {
        let timingDelta: Double?
        let usedFirstDrip: Bool
        var timingPenalty = 0.0

        if let tDrip = target.firstDripSec, let bDrip = baseline.firstDripSec {
            let delta = tDrip - bDrip
            timingDelta = delta
            usedFirstDrip = true
            timingPenalty = abs(delta) * 12.0
        } else if let tBuild = target.pressureBuild2BarSec, let bBuild = baseline.pressureBuild2BarSec {
            let delta = tBuild - bBuild
            timingDelta = delta
            usedFirstDrip = false
            timingPenalty = abs(delta) * 12.0
        } else if (target.pressureBuild2BarSec != nil) != (baseline.pressureBuild2BarSec != nil) {
            timingDelta = nil
            usedFirstDrip = false
            timingPenalty = 35.0
        } else {
            timingDelta = nil
            usedFirstDrip = false
        }

        let waterDelta: Double?
        let waterPenalty: Double
        if let tWater = target.waterAt8sMl, let bWater = baseline.waterAt8sMl {
            let delta = tWater - bWater
            waterDelta = delta
            waterPenalty = abs(delta) * 3.0
        } else {
            waterDelta = nil
            waterPenalty = 0.0
        }

        let totalPenalty = min(100.0, timingPenalty + waterPenalty)
        let score = clampScore(100.0 - totalPenalty)

        let reportedDelta: Double?
        let unit: String
        if let timingDelta {
            reportedDelta = rounded(timingDelta, decimals: 2)
            unit = "s"
        } else if let waterDelta {
            reportedDelta = rounded(waterDelta, decimals: 1)
            unit = "mL"
        } else {
            reportedDelta = nil
            unit = "s"
        }

        let summaryZh: String
        let summaryEn: String
        if let timingDelta {
            let waterPartZh = waterDelta.map { "，前 8 秒注水 \(signed($0, decimals: 1)) mL" } ?? ""
            let waterPartEn = waterDelta.map { ", 8s water \(signed($0, decimals: 1)) mL" } ?? ""
            if abs(timingDelta) < 0.25 && abs(waterDelta ?? 0.0) < 1.5 {
                summaryZh = usedFirstDrip ? "首滴与前 8 秒注水与基准一致" : "建压节奏与前 8 秒注水与基准一致"
                summaryEn = usedFirstDrip ? "First drip and 8s water match baseline" : "Pressure build and 8s water match baseline"
            } else if usedFirstDrip {
                summaryZh = "首滴 \(signed(timingDelta, decimals: 1))s\(waterPartZh)"
                summaryEn = "First drip \(signed(timingDelta, decimals: 1))s\(waterPartEn)"
            } else {
                summaryZh = "建压至 2 bar \(signed(timingDelta, decimals: 1))s\(waterPartZh)"
                summaryEn = "2 bar build \(signed(timingDelta, decimals: 1))s\(waterPartEn)"
            }
        } else if let waterDelta {
            if abs(waterDelta) < 1.5 {
                summaryZh = "前 8 秒注水与基准一致"
                summaryEn = "8s water matches baseline"
            } else {
                summaryZh = "前 8 秒注水 \(signed(waterDelta, decimals: 1)) mL"
                summaryEn = "8s water \(signed(waterDelta, decimals: 1)) mL"
            }
        } else {
            summaryZh = "预浸泡阶段无明显偏差"
            summaryEn = "No pre-infusion drift observed"
        }

        return ConsistencyFactorScore(
            id: ConsistencyFactorScore.FactorID.preinfusion,
            score: score,
            deltaValue: reportedDelta,
            unit: unit,
            summaryZh: summaryZh,
            summaryEn: summaryEn
        )
    }

    /// Weight 25%: effective-zone peak pressure (bar) + time-to-peak drift.
    private static func scorePeakPressure(
        target: ShotFeatures,
        baseline: ShotFeatures
    ) -> ConsistencyFactorScore {
        let peakDelta: Double?
        let peakTimeDelta: Double?
        var penalty = 0.0

        if let tPeak = target.peakPressureBar, let bPeak = baseline.peakPressureBar {
            let delta = tPeak - bPeak
            peakDelta = delta
            penalty += abs(delta) * 25.0
        } else if (target.peakPressureBar != nil) != (baseline.peakPressureBar != nil) {
            peakDelta = nil
            penalty += 40.0
        } else {
            peakDelta = nil
        }

        if let tTime = target.timeToPeakSec, let bTime = baseline.timeToPeakSec {
            let delta = tTime - bTime
            peakTimeDelta = delta
            penalty += abs(delta) * 4.0
        } else {
            peakTimeDelta = nil
        }

        let score = clampScore(100.0 - min(100.0, penalty))

        let summaryZh: String
        let summaryEn: String
        if let peakDelta {
            if abs(peakDelta) < 0.15 && abs(peakTimeDelta ?? 0.0) < 0.5 {
                summaryZh = "峰值压力与达峰时机与基准贴合"
                summaryEn = "Peak pressure and timing match baseline"
            } else {
                let timePartZh = peakTimeDelta.map { "，达峰时机 \(signed($0, decimals: 1))s" } ?? ""
                let timePartEn = peakTimeDelta.map { ", peak time \(signed($0, decimals: 1))s" } ?? ""
                summaryZh = "峰值压力 \(signed(peakDelta, decimals: 1)) bar\(timePartZh)"
                summaryEn = "Peak pressure \(signed(peakDelta, decimals: 1)) bar\(timePartEn)"
            }
        } else {
            summaryZh = "峰值压力样本不足"
            summaryEn = "Limited peak pressure samples"
        }

        return ConsistencyFactorScore(
            id: ConsistencyFactorScore.FactorID.peakPressure,
            score: score,
            deltaValue: peakDelta.map { rounded($0, decimals: 2) },
            unit: "bar",
            summaryZh: summaryZh,
            summaryEn: summaryEn
        )
    }

    /// Weight 30%: mean puck resistance + resistance slope + excess transient channeling spikes.
    private static func scoreResistanceStability(
        target: ShotFeatures,
        baseline: ShotFeatures
    ) -> ConsistencyFactorScore {
        let meanRDelta: Double?
        let meanRPenalty: Double
        if let tR = target.meanResistance, let bR = baseline.meanResistance {
            let delta = tR - bR
            meanRDelta = delta
            let denom = max(bR, 1.0)
            meanRPenalty = min(65.0, (abs(delta) / denom) * 80.0)
        } else if (target.meanResistance != nil) != (baseline.meanResistance != nil) {
            meanRDelta = nil
            meanRPenalty = 35.0
        } else {
            meanRDelta = nil
            meanRPenalty = 0.0
        }

        let slopeDelta: Double?
        let slopePenalty: Double
        if let tSlope = target.resistanceSlopePerSec, let bSlope = baseline.resistanceSlopePerSec {
            let delta = tSlope - bSlope
            slopeDelta = delta
            slopePenalty = min(45.0, abs(delta) * 250.0)
        } else {
            slopeDelta = nil
            slopePenalty = 0.0
        }

        let excessSpikes = max(0.0, target.channelSpikeCount - baseline.channelSpikeCount)
        let spikePenalty = min(60.0, excessSpikes * 18.0)

        let totalPenalty = min(100.0, meanRPenalty + slopePenalty + spikePenalty)
        let score = clampScore(100.0 - totalPenalty)

        let excessSpikeInt = Int(excessSpikes.rounded())
        let summaryZh: String
        let summaryEn: String
        if excessSpikeInt > 0 {
            if let meanRDelta {
                summaryZh = "平均阻力 \(signed(meanRDelta, decimals: 2))，多检出 \(excessSpikeInt) 次通道尖峰"
                summaryEn = "Mean resistance \(signed(meanRDelta, decimals: 2)), +\(excessSpikeInt) channel spike\(excessSpikeInt == 1 ? "" : "s")"
            } else {
                summaryZh = "较基准多检出 \(excessSpikeInt) 次通道尖峰"
                summaryEn = "+\(excessSpikeInt) more channel spike\(excessSpikeInt == 1 ? "" : "s") than baseline"
            }
        } else if let meanRDelta {
            if abs(meanRDelta) < 0.25 && abs(slopeDelta ?? 0.0) < 0.03 {
                summaryZh = "粉饼阻力与侵蚀节奏稳定一致"
                summaryEn = "Puck resistance and erosion match baseline"
            } else {
                let slopePartZh = slopeDelta.map { "，阻力斜率 \(signed($0, decimals: 3))/s" } ?? ""
                let slopePartEn = slopeDelta.map { ", slope \(signed($0, decimals: 3))/s" } ?? ""
                summaryZh = "平均阻力 \(signed(meanRDelta, decimals: 2))\(slopePartZh)"
                summaryEn = "Mean resistance \(signed(meanRDelta, decimals: 2))\(slopePartEn)"
            }
        } else {
            summaryZh = "有效主萃取区样本较少"
            summaryEn = "Limited effective-zone samples"
        }

        return ConsistencyFactorScore(
            id: ConsistencyFactorScore.FactorID.resistanceStability,
            score: score,
            deltaValue: meanRDelta.map { rounded($0, decimals: 2) },
            unit: "bar/(mL/s)",
            summaryZh: summaryZh,
            summaryEn: summaryEn
        )
    }

    /// Weight 25%: tail-30% effective-zone mean water flow + total extraction duration (+ final net yield if scale-backed).
    private static func scoreFinishFlowAndTime(
        target: ShotFeatures,
        baseline: ShotFeatures
    ) -> ConsistencyFactorScore {
        let tailFlowDelta: Double?
        let flowPenalty: Double
        if let tFlow = target.tail30MeanFlowMlPerSec, let bFlow = baseline.tail30MeanFlowMlPerSec {
            let delta = tFlow - bFlow
            tailFlowDelta = delta
            flowPenalty = min(65.0, abs(delta) * 35.0)
        } else if (target.tail30MeanFlowMlPerSec != nil) != (baseline.tail30MeanFlowMlPerSec != nil) {
            tailFlowDelta = nil
            flowPenalty = 30.0
        } else {
            tailFlowDelta = nil
            flowPenalty = 0.0
        }

        let durationDelta = target.totalDurationSec - baseline.totalDurationSec
        let durationPenalty = min(65.0, abs(durationDelta) * 5.0)

        let weightDelta: Double?
        let weightPenalty: Double
        if let tWeight = target.finalNetBeverageG, let bWeight = baseline.finalNetBeverageG {
            let delta = tWeight - bWeight
            weightDelta = delta
            weightPenalty = min(45.0, abs(delta) * 6.0)
        } else {
            weightDelta = nil
            weightPenalty = 0.0
        }

        let totalPenalty = min(100.0, flowPenalty + durationPenalty + weightPenalty)
        let score = clampScore(100.0 - totalPenalty)

        let summaryZh: String
        let summaryEn: String
        if abs(durationDelta) < 0.8 && abs(tailFlowDelta ?? 0.0) < 0.15 && abs(weightDelta ?? 0.0) < 0.8 {
            summaryZh = "尾段流速与总耗时与基准一致"
            summaryEn = "Finish flow and total time match baseline"
        } else {
            let flowPartZh = tailFlowDelta.map { "尾段流速 \(signed($0, decimals: 2)) mL/s，" } ?? ""
            let flowPartEn = tailFlowDelta.map { "Finish flow \(signed($0, decimals: 2)) mL/s, " } ?? ""
            let weightPartZh = weightDelta.map { "，净液重 \(signed($0, decimals: 1))g" } ?? ""
            let weightPartEn = weightDelta.map { ", yield \(signed($0, decimals: 1))g" } ?? ""
            summaryZh = "\(flowPartZh)总耗时 \(signed(durationDelta, decimals: 1))s\(weightPartZh)"
            summaryEn = "\(flowPartEn)time \(signed(durationDelta, decimals: 1))s\(weightPartEn)"
        }

        return ConsistencyFactorScore(
            id: ConsistencyFactorScore.FactorID.finishFlowAndTime,
            score: score,
            deltaValue: rounded(durationDelta, decimals: 1),
            unit: "s",
            summaryZh: summaryZh,
            summaryEn: summaryEn
        )
    }

    // MARK: - Numeric Formatting Utilities

    private static func clampScore(_ raw: Double) -> Int {
        guard raw.isFinite else { return 0 }
        return min(100, max(0, Int(raw.rounded())))
    }

    private static func rounded(_ value: Double, decimals: Int) -> Double {
        guard value.isFinite else { return 0.0 }
        let factor = pow(10.0, Double(decimals))
        let scaled = (value * factor).rounded() / factor
        return scaled == -0.0 ? 0.0 : scaled
    }

    private static func signed(_ value: Double, decimals: Int) -> String {
        let clean = rounded(value, decimals: decimals)
        return String(format: "%+.\(decimals)f", locale: posixLocale, clean)
    }
}
