import Foundation
import Testing
@testable import HoyiData

@Suite("v0.13.0 ShotConsistencyScorer Pure Engine")
struct ShotConsistencyScorerTests {

    // MARK: - Fixture Builders

    private func makeShotPoints(
        durationSeconds: Int = 28,
        stepMs: Int64 = 200,
        preinfusionSeconds: Double = 6.0,
        peakPressureBar: Double = 9.0,
        steadyFlowMlPerSec: Double = 2.0,
        tailFlowMlPerSec: Double? = nil,
        includeScaleBeverage: Bool = true,
        firstDripSeconds: Double = 6.5,
        finalBeverageGrams: Double = 36.0,
        channelSpikeTimesSec: [Double] = []
    ) -> [ShotPoint] {
        let count = max(2, Int((Double(durationSeconds) * 1_000.0) / Double(stepMs)) + 1)
        var points: [ShotPoint] = []
        points.reserveCapacity(count)

        let effectiveTailFlow = tailFlowMlPerSec ?? steadyFlowMlPerSec
        let totalSec = Double(durationSeconds)
        var cumulativeWaterTenths = 0.0

        for idx in 0..<count {
            let elapsedMs = Int64(idx) * stepMs
            let t = Double(elapsedMs) / 1_000.0

            var pressureBar: Double
            var flowMlPerSec: Double

            if t < preinfusionSeconds * 0.4 {
                pressureBar = 1.0 + 1.5 * (t / max(preinfusionSeconds * 0.4, 0.1))
                flowMlPerSec = 3.2
            } else if t < preinfusionSeconds {
                pressureBar = 2.5 + 1.5 * ((t - preinfusionSeconds * 0.4) / max(preinfusionSeconds * 0.6, 0.1))
                flowMlPerSec = 1.6
            } else if t < preinfusionSeconds + 3.0 {
                let frac = (t - preinfusionSeconds) / 3.0
                pressureBar = 4.0 + (peakPressureBar - 4.0) * frac
                flowMlPerSec = 1.6 + (steadyFlowMlPerSec - 1.6) * frac
            } else if t < totalSec * 0.72 {
                pressureBar = peakPressureBar
                flowMlPerSec = steadyFlowMlPerSec
            } else {
                let tailSpan = max(totalSec * 0.28, 1.0)
                let frac = min(1.0, (t - totalSec * 0.72) / tailSpan)
                pressureBar = peakPressureBar - 0.8 * frac
                flowMlPerSec = steadyFlowMlPerSec + (effectiveTailFlow - steadyFlowMlPerSec) * frac
            }

            // Inject transient channeling spikes: pressure drops while flow surges sharply over ~1.0s
            for spikeT in channelSpikeTimesSec {
                if t >= spikeT && t <= spikeT + 1.1 {
                    let frac = (t - spikeT) / 1.1
                    pressureBar = max(2.5, pressureBar - 2.6 * frac)
                    flowMlPerSec += 2.6 * frac
                } else if t > spikeT + 1.1 && t <= spikeT + 2.0 {
                    pressureBar = max(2.5, pressureBar - 2.2)
                    flowMlPerSec += 2.0
                }
            }

            let dtSec = Double(stepMs) / 1_000.0
            if idx > 0 {
                cumulativeWaterTenths += max(0.0, flowMlPerSec) * dtSec * 10.0
            }

            let beverageHundredths: Int?
            let beverageSource: BeverageWeightSource?
            let beverageSegmentId: Int?
            if includeScaleBeverage {
                if t < firstDripSeconds {
                    beverageHundredths = 0
                } else {
                    let dripSpan = max(totalSec - firstDripSeconds, 1.0)
                    let progress = min(1.0, max(0.0, (t - firstDripSeconds) / dripSpan))
                    let grams = 0.6 + (finalBeverageGrams - 0.6) * progress
                    beverageHundredths = Int((grams * 100.0).rounded())
                }
                beverageSource = .confirmed
                beverageSegmentId = 1
            } else {
                beverageHundredths = nil
                beverageSource = nil
                beverageSegmentId = nil
            }

            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: max(0, Int((pressureBar * 10.0).rounded())),
                    machineFlowTenthsMlPerSecond: max(0, Int((flowMlPerSec * 10.0).rounded())),
                    waterTenthsMl: max(0, Int(cumulativeWaterTenths.rounded())),
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: beverageHundredths.map { $0 + 15_000 },
                    brewing: true,
                    statusBits: 0x40,
                    beverageHundredthsGram: beverageHundredths,
                    beverageSource: beverageSource,
                    beverageSegmentId: beverageSegmentId
                )
            )
        }

        return points
    }

    private func makeInput(
        id: String,
        curveId: String = "curve-classic",
        beanId: String? = "bean-ethiopia",
        startedAtMs: Int64 = 1_700_000_000_000,
        status: ShotStatus = .ended,
        points: [ShotPoint]? = nil
    ) -> ConsistencyShotInput {
        let resolvedPoints = points ?? makeShotPoints()
        return ConsistencyShotInput(
            id: id,
            curveId: curveId,
            beanId: beanId,
            startedAtMs: startedAtMs,
            elapsedMs: resolvedPoints.last?.elapsedMs,
            status: status,
            points: resolvedPoints
        )
    }

    // MARK: - 1. Pinned Ghost Precedence

    @Test("prefersSameCurvePinnedGhostOverRecentMedian")
    func prefersSameCurvePinnedGhostOverRecentMedian() throws {
        let ghostPoints = makeShotPoints(peakPressureBar: 8.8, steadyFlowMlPerSec: 1.9)
        let targetPoints = makeShotPoints(peakPressureBar: 8.8, steadyFlowMlPerSec: 1.9)
        let peerPoints = makeShotPoints(peakPressureBar: 6.5, steadyFlowMlPerSec: 3.1)

        let target = makeInput(id: "shot-target", startedAtMs: 1_700_000_090_000, points: targetPoints)
        let ghost = makeInput(id: "shot-ghost", startedAtMs: 1_700_000_010_000, points: ghostPoints)
        let recentPeers = (1...5).map { idx in
            makeInput(
                id: "shot-peer-\(idx)",
                startedAtMs: 1_700_000_020_000 + Int64(idx) * 10_000,
                points: peerPoints
            )
        }

        let report = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: [ghost] + recentPeers,
            pinnedGhostShotId: ghost.id
        )

        #expect(report.baselineKind == .pinnedGhost)
        #expect(report.baselineShotIds == [ghost.id])
        #expect(report.baselineSampleCount == 1)
        #expect(report.score == 100)
        #expect(report.factors.count == 4)
        #expect(report.factors.map(\.id) == [
            ConsistencyFactorScore.FactorID.preinfusion,
            ConsistencyFactorScore.FactorID.peakPressure,
            ConsistencyFactorScore.FactorID.resistanceStability,
            ConsistencyFactorScore.FactorID.finishFlowAndTime,
        ])
        #expect(!report.baselineLabelZh.isEmpty)
        #expect(!report.baselineLabelEn.isEmpty)

        // Pinning target itself MUST NOT score target against itself; falls back to recent median.
        let selfPinnedReport = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: [target] + recentPeers,
            pinnedGhostShotId: target.id
        )
        #expect(selfPinnedReport.baselineKind == .recentCurveMedian)
        #expect(!selfPinnedReport.baselineShotIds.contains(target.id))
        #expect(selfPinnedReport.baselineSampleCount == 5)
    }

    // MARK: - 2. Cross-Curve Ghost Rejection, Same-Bean Preference, Self Exclusion

    @Test("ignoresDifferentCurvePinnedGhostAndExcludesSelf")
    func ignoresDifferentCurvePinnedGhostAndExcludesSelf() throws {
        let target = makeInput(
            id: "shot-target",
            curveId: "curve-a",
            beanId: "bean-1",
            startedAtMs: 1_700_000_500_000
        )

        // Pinned ghost belongs to a DIFFERENT curve -> must be ignored
        let otherCurveGhost = makeInput(
            id: "shot-ghost-other-curve",
            curveId: "curve-b",
            beanId: "bean-1",
            startedAtMs: 1_700_000_490_000
        )

        // 6 ended valid same-bean same-curve shots -> only the 5 most recent should be selected
        let sameBeanPeers = (1...6).map { idx in
            makeInput(
                id: "same-bean-\(idx)",
                curveId: "curve-a",
                beanId: "bean-1",
                startedAtMs: 1_700_000_100_000 + Int64(idx) * 10_000
            )
        }

        // Cross-bean same-curve shots (even newer timestamps) -> must NOT displace same-bean peers
        let crossBeanPeers = (1...3).map { idx in
            makeInput(
                id: "cross-bean-\(idx)",
                curveId: "curve-a",
                beanId: "bean-2",
                startedAtMs: 1_700_000_400_000 + Int64(idx) * 10_000
            )
        }

        // Invalid peers that must be skipped
        let unknownStatusPeer = makeInput(
            id: "invalid-unknown",
            curveId: "curve-a",
            beanId: "bean-1",
            startedAtMs: 1_700_000_480_000,
            status: .unknown
        )
        let emptySamplesPeer = makeInput(
            id: "invalid-empty",
            curveId: "curve-a",
            beanId: "bean-1",
            startedAtMs: 1_700_000_485_000,
            status: .ended,
            points: []
        )

        let report = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: [target, otherCurveGhost, unknownStatusPeer, emptySamplesPeer] + sameBeanPeers + crossBeanPeers,
            pinnedGhostShotId: otherCurveGhost.id
        )

        #expect(report.baselineKind == .recentCurveMedian)
        #expect(report.baselineSampleCount == 5)
        #expect(report.baselineShotIds.count == 5)
        #expect(!report.baselineShotIds.contains(target.id))
        #expect(!report.baselineShotIds.contains(otherCurveGhost.id))
        #expect(!report.baselineShotIds.contains("same-bean-1")) // oldest 6th shot dropped
        #expect(Set(report.baselineShotIds) == Set(["same-bean-2", "same-bean-3", "same-bean-4", "same-bean-5", "same-bean-6"]))

        // Cross-bean fallback when target has a brand-new bean on the same curve
        let newBeanTarget = makeInput(
            id: "shot-new-bean",
            curveId: "curve-a",
            beanId: "bean-brand-new",
            startedAtMs: 1_700_000_600_000
        )
        let crossBeanFallback = ShotConsistencyScorer.scoreSingle(
            target: newBeanTarget,
            historyCandidates: [newBeanTarget, otherCurveGhost] + crossBeanPeers,
            pinnedGhostShotId: nil
        )
        #expect(crossBeanFallback.baselineKind == .recentCurveMedian)
        #expect(crossBeanFallback.baselineSampleCount == 3)
        #expect(Set(crossBeanFallback.baselineShotIds) == Set(["cross-bean-1", "cross-bean-2", "cross-bean-3"]))
    }

    // MARK: - 3. Honest Cold-Start / Insufficient Baseline (Never Fabricate Score)

    @Test("returnsInsufficientBaselineHonestlyWhenNoValidPeersExist")
    func returnsInsufficientBaselineHonestlyWhenNoValidPeersExist() {
        let target = makeInput(id: "shot-first", curveId: "curve-new", beanId: "bean-1")

        // Case A: Empty history
        let emptyReport = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: [],
            pinnedGhostShotId: nil
        )
        #expect(emptyReport.baselineKind == .insufficientBaseline)
        #expect(emptyReport.score == nil)
        #expect(emptyReport.baselineShotIds.isEmpty)
        #expect(emptyReport.baselineSampleCount == 0)
        #expect(emptyReport.factors.isEmpty)

        // Case B: Only self, other curves, non-ended statuses, empty samples, and all-zero samples
        let allZeroPoints = (0..<10).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 200,
                pressureTenthsBar: 0,
                machineFlowTenthsMlPerSecond: 0,
                waterTenthsMl: 0,
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let invalidCandidates: [ConsistencyShotInput] = [
            target,
            makeInput(id: "other-curve", curveId: "curve-other", beanId: "bean-1"),
            makeInput(id: "status-unknown", curveId: "curve-new", status: .unknown),
            makeInput(id: "status-running", curveId: "curve-new", status: .running),
            makeInput(id: "status-not-started", curveId: "curve-new", status: .notStarted),
            makeInput(id: "empty-points", curveId: "curve-new", status: .ended, points: []),
            makeInput(id: "all-zero-points", curveId: "curve-new", status: .ended, points: allZeroPoints),
        ]

        let coldReport = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: invalidCandidates,
            pinnedGhostShotId: "status-unknown"
        )
        #expect(coldReport.baselineKind == .insufficientBaseline)
        #expect(coldReport.score == nil)
        #expect(coldReport.baselineShotIds.isEmpty)
        #expect(coldReport.baselineSampleCount == 0)
        #expect(coldReport.factors.isEmpty)

        // Case C: Target itself has empty samples -> honest insufficientBaseline
        let emptyTarget = makeInput(id: "target-empty", curveId: "curve-new", points: [])
        let peer = makeInput(id: "valid-peer", curveId: "curve-new")
        let emptyTargetReport = ShotConsistencyScorer.scoreSingle(
            target: emptyTarget,
            historyCandidates: [peer],
            pinnedGhostShotId: peer.id
        )
        #expect(emptyTargetReport.baselineKind == .insufficientBaseline)
        #expect(emptyTargetReport.score == nil)
        #expect(emptyTargetReport.factors.isEmpty)
    }

    // MARK: - 4. Identical Shots = 100 & Drifted Shot Drops Matching Factors

    @Test("identicalShotsScore100AndDriftedShotDropsMatchingFactors")
    func identicalShotsScore100AndDriftedShotDropsMatchingFactors() throws {
        let basePoints = makeShotPoints(
            durationSeconds: 28,
            preinfusionSeconds: 6.0,
            peakPressureBar: 8.5,
            steadyFlowMlPerSec: 1.9,
            tailFlowMlPerSec: 2.1,
            includeScaleBeverage: true,
            firstDripSeconds: 6.4,
            finalBeverageGrams: 36.0,
            channelSpikeTimesSec: []
        )
        let baseline = makeInput(id: "shot-base", startedAtMs: 1_700_000_010_000, points: basePoints)
        let identical = makeInput(id: "shot-identical", startedAtMs: 1_700_000_020_000, points: basePoints)

        let identicalReport = ShotConsistencyScorer.scoreSingle(
            target: identical,
            historyCandidates: [baseline],
            pinnedGhostShotId: baseline.id
        )
        #expect(identicalReport.score == 100)
        #expect(identicalReport.factors.count == 4)
        for factor in identicalReport.factors {
            #expect(factor.score == 100)
        }

        // Drifted shot: +2.0 bar higher peak pressure + 2 distinct channeling spikes
        let driftedPoints = makeShotPoints(
            durationSeconds: 28,
            preinfusionSeconds: 6.0,
            peakPressureBar: 10.5,
            steadyFlowMlPerSec: 1.9,
            tailFlowMlPerSec: 2.1,
            includeScaleBeverage: true,
            firstDripSeconds: 6.4,
            finalBeverageGrams: 36.0,
            channelSpikeTimesSec: [12.0, 18.0]
        )
        let driftedAnalysis = ShotPhysicsDiagnostics.analyze(points: driftedPoints)
        #expect(driftedAnalysis.summary.transientChannelSpikeCount >= 2)

        let drifted = makeInput(id: "shot-drifted", startedAtMs: 1_700_000_030_000, points: driftedPoints)
        let driftedReport = ShotConsistencyScorer.scoreSingle(
            target: drifted,
            historyCandidates: [baseline],
            pinnedGhostShotId: baseline.id
        )

        let overall = try #require(driftedReport.score)
        #expect((0...100).contains(overall))
        #expect(overall < 85)

        let peakFactor = try #require(driftedReport.factors.first { $0.id == ConsistencyFactorScore.FactorID.peakPressure })
        let resistanceFactor = try #require(driftedReport.factors.first { $0.id == ConsistencyFactorScore.FactorID.resistanceStability })
        let preFactor = try #require(driftedReport.factors.first { $0.id == ConsistencyFactorScore.FactorID.preinfusion })
        let finishFactor = try #require(driftedReport.factors.first { $0.id == ConsistencyFactorScore.FactorID.finishFlowAndTime })

        #expect(peakFactor.score < 65)
        #expect((peakFactor.deltaValue ?? 0) > 1.5)
        #expect(resistanceFactor.score < 65)

        // Weighted total matches 20% / 25% / 30% / 25%
        let expectedWeighted = Int(
            (0.20 * Double(preFactor.score)
                + 0.25 * Double(peakFactor.score)
                + 0.30 * Double(resistanceFactor.score)
                + 0.25 * Double(finishFactor.score)).rounded()
        )
        #expect(overall == expectedWeighted)

        // Unscaled shots (no net beverage evidence) gracefully fall back to 2.0 bar pressure-build timing
        let unscaledBase = makeInput(
            id: "unscaled-base",
            points: makeShotPoints(includeScaleBeverage: false)
        )
        let unscaledTarget = makeInput(
            id: "unscaled-target",
            points: makeShotPoints(preinfusionSeconds: 9.0, includeScaleBeverage: false)
        )
        let unscaledReport = ShotConsistencyScorer.scorePair(primary: unscaledTarget, reference: unscaledBase)
        #expect(unscaledReport.baselineKind == .comparisonShot)
        #expect(unscaledReport.score != nil)
        #expect(unscaledReport.factors.count == 4)
        for factor in unscaledReport.factors {
            #expect((0...100).contains(factor.score))
            if let d = factor.deltaValue {
                #expect(d.isFinite)
            }
        }
    }

    // MARK: - 5. Dual-Shot Pair Comparison Always Returns .comparisonShot

    @Test("scoresDualShotPairAlwaysAsComparisonShot")
    func scoresDualShotPairAlwaysAsComparisonShot() throws {
        let primary = makeInput(
            id: "cup-a",
            curveId: "curve-alpha",
            points: makeShotPoints(durationSeconds: 30, peakPressureBar: 9.0, tailFlowMlPerSec: 2.4)
        )
        let reference = makeInput(
            id: "cup-b",
            curveId: "curve-beta",
            points: makeShotPoints(durationSeconds: 26, peakPressureBar: 8.2, tailFlowMlPerSec: 1.8)
        )

        let report = ShotConsistencyScorer.scorePair(primary: primary, reference: reference)
        #expect(report.baselineKind == .comparisonShot)
        #expect(report.baselineShotIds == [reference.id])
        #expect(report.baselineSampleCount == 1)
        let score = try #require(report.score)
        #expect((0...100).contains(score))
        #expect(report.factors.count == 4)

        // Sub-threshold / empty pair still returns .comparisonShot cleanly without NaN
        let sparseA = makeInput(id: "sparse-a", points: [])
        let sparseB = makeInput(id: "sparse-b", points: [])
        let sparseReport = ShotConsistencyScorer.scorePair(primary: sparseA, reference: sparseB)
        #expect(sparseReport.baselineKind == .comparisonShot)
        #expect(sparseReport.score != nil)
        #expect(sparseReport.factors.count == 4)
        for factor in sparseReport.factors {
            #expect((0...100).contains(factor.score))
            if let delta = factor.deltaValue {
                #expect(delta.isFinite)
            }
        }
    }

    // MARK: - 6. Canonical JSONKey & Codable Roundtrip

    @Test("jsonKeysAndCodableRoundtripMatchCanonicalSchema")
    func jsonKeysAndCodableRoundtripMatchCanonicalSchema() throws {
        let entry = ShotHistoryEntry(
            id: "shot-entry-1",
            curveId: "curve-x",
            startedAtMs: 1_700_000_000_000,
            endedAtMs: 1_700_000_028_000,
            elapsedMs: 28_000,
            status: .ended,
            weightHundredthsGram: 3_600
        )
        let notes = BrewJournalNotes(beanId: "bean-kenya")
        let inputA = ConsistencyShotInput(entry: entry, points: makeShotPoints(), notes: notes)
        let inputB = makeInput(id: "shot-entry-2", curveId: "curve-x", beanId: "bean-kenya")

        let scored = ShotConsistencyScorer.scoreSingle(
            target: inputA,
            historyCandidates: [inputB],
            pinnedGhostShotId: nil
        )
        let encoded = try JSONEncoder().encode(scored)
        let decoded = try JSONDecoder().decode(ShotConsistencyReport.self, from: encoded)
        #expect(decoded == scored)

        let jsonObj = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(jsonObj[ShotConsistencyReport.JSONKey.score] != nil)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.baselineKind] as? String == ConsistencyBaselineKind.recentCurveMedian.rawValue)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.baselineShotIds] != nil)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.baselineSampleCount] as? Int == 1)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.baselineLabelZh] as? String == scored.baselineLabelZh)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.baselineLabelEn] as? String == scored.baselineLabelEn)
        #expect(jsonObj[ShotConsistencyReport.JSONKey.factors] != nil)
        #expect(ShotConsistencyReport.JSONKey.consistencyReport == "consistencyReport")
        #expect(ShotConsistencyReport.JSONKey.insufficientBaselineValue == "insufficientBaseline")

        // Roundtrip insufficientBaseline with score == nil
        let cold = ShotConsistencyScorer.scoreSingle(
            target: inputA,
            historyCandidates: [],
            pinnedGhostShotId: nil
        )
        let coldEncoded = try JSONEncoder().encode(cold)
        let coldDecoded = try JSONDecoder().decode(ShotConsistencyReport.self, from: coldEncoded)
        #expect(coldDecoded == cold)
        #expect(coldDecoded.score == nil)
    }

    // MARK: - 7. Median Outlier Resistance & Post-Stop Drip Isolation

    @Test("medianBaselineResistsSingleOutlierAndPostStopDripDoesNotStretchDuration")
    func medianBaselineResistsSingleOutlierAndPostStopDripDoesNotStretchDuration() throws {
        // 4 consistent good shots + 1 wildly bad outlier -> median stays anchored to the good cluster
        let goodPoints = makeShotPoints(durationSeconds: 28, peakPressureBar: 9.0, steadyFlowMlPerSec: 2.0)
        let badOutlierPoints = makeShotPoints(
            durationSeconds: 42,
            peakPressureBar: 4.5,
            steadyFlowMlPerSec: 4.8,
            channelSpikeTimesSec: [12.0, 20.0]
        )

        let peers: [ConsistencyShotInput] = [
            makeInput(id: "good-1", startedAtMs: 1_700_000_010_000, points: goodPoints),
            makeInput(id: "good-2", startedAtMs: 1_700_000_020_000, points: goodPoints),
            makeInput(id: "outlier-3", startedAtMs: 1_700_000_030_000, points: badOutlierPoints),
            makeInput(id: "good-4", startedAtMs: 1_700_000_040_000, points: goodPoints),
            makeInput(id: "good-5", startedAtMs: 1_700_000_050_000, points: goodPoints),
        ]

        // Target has a trailing post-stop drip point (brewing: false, +4s later) with same final 36.0g yield
        var targetWithDrip = goodPoints
        targetWithDrip.append(
            ShotPoint(
                elapsedMs: 32_000,
                pressureTenthsBar: 0,
                machineFlowTenthsMlPerSecond: 0,
                waterTenthsMl: goodPoints.last?.waterTenthsMl ?? 600,
                temperatureHundredthsC: 9_200,
                weightHundredthsGram: 18_600,
                brewing: false,
                statusBits: 0x00,
                beverageHundredthsGram: 3_600,
                beverageSource: .confirmed,
                beverageSegmentId: 1
            )
        )

        let target = ConsistencyShotInput(
            id: "target-with-drip",
            curveId: "curve-classic",
            beanId: "bean-ethiopia",
            startedAtMs: 1_700_000_060_000,
            elapsedMs: nil, // infer duration strictly from active brewing points, NOT trailing brewing == false drip
            status: .ended,
            points: targetWithDrip
        )

        let report = ShotConsistencyScorer.scoreSingle(
            target: target,
            historyCandidates: peers,
            pinnedGhostShotId: nil
        )
        #expect(report.baselineKind == .recentCurveMedian)
        #expect(report.baselineSampleCount == 5)
        #expect(report.score == 100)
        let finishFactor = try #require(report.factors.first { $0.id == ConsistencyFactorScore.FactorID.finishFlowAndTime })
        #expect(finishFactor.deltaValue == 0.0)
    }
}
