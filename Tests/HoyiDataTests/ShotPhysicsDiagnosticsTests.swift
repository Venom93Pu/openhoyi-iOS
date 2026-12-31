import Foundation
import Testing
@testable import HoyiData
import HoyiProtocol

@Suite("M7 ShotPhysicsDiagnostics Pure Engine & DomainReadOnlyQuery Serialization")
struct ShotPhysicsDiagnosticsTests {

    private func parseJSONObject(_ json: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(json.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    // MARK: - 1. Step-Noise Smoothing & Zero False Channel Spikes

    @Test("quantizedStepNoiseIsSmoothedWithoutFalseChannelSpikes")
    func quantizedStepNoiseIsSmoothedWithoutFalseChannelSpikes() throws {
        // Simulate steady 10 Hz extraction at ~9.0 bar and ~2.0 mL/s with realistic 0.1 bar / 0.1 mL/s quantization ripple.
        var points: [ShotPoint] = []
        var waterTenths = 0
        for i in 0..<120 {
            let elapsedMs = Int64(i) * 100
            let pStep = (i % 2 == 0) ? 90 : 91 // 9.0 / 9.1 bar step noise
            let qStep = (i % 3 == 0) ? 21 : 20 // 2.0 / 2.1 mL/s step noise
            waterTenths += (i % 5 == 0) ? 3 : 2
            let tempHundredths = 9300 + (i % 2 == 0 ? 5 : -5)
            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pStep,
                    machineFlowTenthsMlPerSecond: qStep,
                    waterTenthsMl: waterTenths,
                    temperatureHundredthsC: tempHundredths,
                    weightHundredthsGram: nil,
                    brewing: true,
                    statusBits: 0x40
                )
            )
        }
        let originalCopy = points
        let analysis = ShotPhysicsDiagnostics.analyze(points: points)

        // Never mutates input samples
        #expect(points == originalCopy)
        #expect(analysis.series.count == points.count)
        #expect(analysis.summary.effectiveSampleCount == points.count)
        #expect(analysis.summary.transientChannelSpikeCount == 0)
        #expect(analysis.summary.peakChannelSpikeSeconds == nil)

        // Mean resistance near 9.05 / 2.03 ≈ 4.45
        let meanR = try #require(analysis.summary.meanPuckResistance)
        #expect(meanR > 4.2 && meanR < 4.7)

        // Steady slope near 0
        let slope = try #require(analysis.summary.resistanceSlopePerSec)
        #expect(abs(slope) < 0.05)

        // Without scale net beverage evidence, scale-backed fields MUST stay nil
        #expect(analysis.summary.hasScaleNetBeverageEvidence == false)
        #expect(analysis.summary.firstDripSeconds == nil)
        #expect(analysis.summary.machinePlusPuckRetentionMl == nil)

        // Steady temperature mean ~93.0°C, tiny drift
        let tempMean = try #require(analysis.summary.steadyStateTempMeanC)
        #expect(abs(tempMean - 93.0) < 0.1)
        let tempDrift = try #require(analysis.summary.steadyStateTempDriftC)
        #expect(abs(tempDrift) < 0.2)
    }

    // MARK: - 2. Effective-Zone Gating & Divide-by-Zero / Blowup Protection

    @Test("effectiveZoneGateProtectsAgainstDivideByZeroAndLowPressurePreinfusion")
    func effectiveZoneGateProtectsAgainstDivideByZeroAndLowPressurePreinfusion() {
        let points: [ShotPoint] = [
            // Zero flow & zero pressure
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 0, machineFlowTenthsMlPerSecond: 0, waterTenthsMl: 0, temperatureHundredthsC: 9300, weightHundredthsGram: nil, brewing: true),
            // High pressure, flow below gate (0.2 mL/s < 0.3 mL/s) -> must NOT divide-by-near-zero
            ShotPoint(elapsedMs: 200, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 2, waterTenthsMl: 2, temperatureHundredthsC: 9300, weightHundredthsGram: nil, brewing: true),
            // Low pressure preinfusion (1.2 bar < 1.5 bar), high flow -> must stay gated out
            ShotPoint(elapsedMs: 400, pressureTenthsBar: 12, machineFlowTenthsMlPerSecond: 35, waterTenthsMl: 10, temperatureHundredthsC: 9300, weightHundredthsGram: nil, brewing: true),
            // Explicit non-brewing pause -> must stay gated out
            ShotPoint(elapsedMs: 600, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 12, temperatureHundredthsC: 9300, weightHundredthsGram: nil, brewing: false),
            // Negative / zero flow edge
            ShotPoint(elapsedMs: 800, pressureTenthsBar: 110, machineFlowTenthsMlPerSecond: 0, waterTenthsMl: 12, temperatureHundredthsC: 9300, weightHundredthsGram: nil, brewing: true),
        ]

        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        #expect(analysis.summary.effectiveSampleCount == 0)
        #expect(analysis.summary.meanPuckResistance == nil)
        #expect(analysis.summary.resistanceSlopePerSec == nil)
        #expect(analysis.summary.transientChannelSpikeCount == 0)
        for pt in analysis.series {
            #expect(pt.inEffectiveZone == false)
            #expect(pt.puckResistanceBarPerMlS == nil)
            #expect(pt.conductanceMlSPerBar == nil)
            #expect(pt.conductanceDerivative == nil)
        }

        // Extreme valid point (12.0 bar / 0.3 mL/s = 40.0) clamps to maxPuckResistanceBarPerMlS (30.0)
        let extremePoints: [ShotPoint] = (0..<5).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 200,
                pressureTenthsBar: 120,
                machineFlowTenthsMlPerSecond: 3,
                waterTenthsMl: idx * 2,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let extremeAnalysis = ShotPhysicsDiagnostics.analyze(points: extremePoints)
        #expect(extremeAnalysis.summary.effectiveSampleCount == 5)
        for pt in extremeAnalysis.series {
            #expect(pt.puckResistanceBarPerMlS == ShotPhysicsDiagnostics.maxPuckResistanceBarPerMlS)
            #expect(pt.conductanceMlSPerBar != nil && pt.conductanceMlSPerBar!.isFinite)
        }
    }

    // MARK: - 3. Real Channeling Spike Detection vs. Pump Ramp-Up Rejection

    @Test("detectsTransientChannelingSpikeAndIgnoresInitialPumpRampUp")
    func detectsTransientChannelingSpikeAndIgnoresInitialPumpRampUp() throws {
        var points: [ShotPoint] = []
        var water = 0
        for i in 0..<150 {
            let elapsedMs = Int64(i) * 100 // 0.0s .. 14.9s
            let pTenths: Int
            let qTenths: Int
            if i < 15 {
                // Active pump ramp-up from 2.0 bar -> 9.0 bar over 1.5s (should NOT trigger channeling)
                pTenths = 20 + (i * 70) / 15
                qTenths = 18
            } else if i < 70 {
                // Steady 9.0 bar, 1.8 mL/s (C = 0.20)
                pTenths = 90
                qTenths = 18
            } else if i < 82 {
                // Sudden puck channeling at t = 7.0s..8.2s: pressure drops 9.0->6.5 bar, flow surges 1.8->4.2 mL/s
                let frac = Double(i - 70) / 12.0
                pTenths = Int((90.0 - 25.0 * frac).rounded())
                qTenths = Int((18.0 + 24.0 * frac).rounded())
            } else {
                // Post-channel degraded plateau
                pTenths = 65
                qTenths = 42
            }
            water += max(1, qTenths / 10)
            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: water,
                    temperatureHundredthsC: 9300,
                    weightHundredthsGram: nil,
                    brewing: true
                )
            )
        }

        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        #expect(analysis.summary.transientChannelSpikeCount >= 1)
        let peakSec = try #require(analysis.summary.peakChannelSpikeSeconds)
        #expect(peakSec >= 6.5 && peakSec <= 8.8)

        // Erosion / collapse yields clearly negative resistance slope
        let slope = try #require(analysis.summary.resistanceSlopePerSec)
        #expect(slope < -0.1)
    }

    // MARK: - 4. Scale-Free Nil Invariant & No Cross-Segment First-Drip Interpolation

    @Test("firstDripAndRetentionRequireNetBeverageAndNeverBridgeAcrossSegmentBoundary")
    func firstDripAndRetentionRequireNetBeverageAndNeverBridgeAcrossSegmentBoundary() throws {
        // Case A: Raw scale weight ONLY (no net beverage sidecar) -> must NOT fabricate first drip or retention
        let rawScaleOnly: [ShotPoint] = (0..<20).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 500,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 10,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: 15_000 + i * 200, // cup + liquid raw weight
                brewing: true,
                beverageHundredthsGram: nil,
                beverageSource: nil,
                beverageSegmentId: nil
            )
        }
        let rawOnlyAnalysis = ShotPhysicsDiagnostics.analyze(points: rawScaleOnly)
        #expect(rawOnlyAnalysis.summary.hasScaleNetBeverageEvidence == false)
        #expect(rawOnlyAnalysis.summary.firstDripSeconds == nil)
        #expect(rawOnlyAnalysis.summary.machinePlusPuckRetentionMl == nil)

        // Case B: Segment break right between two single >=0.5g points MUST NOT falsely chain as 2 consecutive points;
        // real sustained >=0.5g starts in segment 1 at t = 6.0s.
        let segmentedPoints: [ShotPoint] = [
            ShotPoint(elapsedMs: 1_000, pressureTenthsBar: 40, machineFlowTenthsMlPerSecond: 15, waterTenthsMl: 50, temperatureHundredthsC: 9300, weightHundredthsGram: 20, brewing: true, beverageHundredthsGram: 20, beverageSource: .estimated, beverageSegmentId: 0),
            // Isolated single-frame spike >= 0.5g in segment 0
            ShotPoint(elapsedMs: 2_000, pressureTenthsBar: 60, machineFlowTenthsMlPerSecond: 18, waterTenthsMl: 100, temperatureHundredthsC: 9300, weightHundredthsGram: 60, brewing: true, beverageHundredthsGram: 60, beverageSource: .estimated, beverageSegmentId: 0),
            // Segment switches to 1 (tare/reconnect boundary) with 1 point >= 0.5g then drops below 0.5g
            ShotPoint(elapsedMs: 2_500, pressureTenthsBar: 85, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 130, temperatureHundredthsC: 9300, weightHundredthsGram: 55, brewing: true, beverageHundredthsGram: 55, beverageSource: .confirmed, beverageSegmentId: 1),
            ShotPoint(elapsedMs: 3_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 160, temperatureHundredthsC: 9300, weightHundredthsGram: 10, brewing: true, beverageHundredthsGram: 10, beverageSource: .confirmed, beverageSegmentId: 1),
            // True sustained first drip begins at 6.0s (6000 ms) inside segment 1
            ShotPoint(elapsedMs: 6_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 300, temperatureHundredthsC: 9300, weightHundredthsGram: 55, brewing: true, beverageHundredthsGram: 55, beverageSource: .confirmed, beverageSegmentId: 1),
            ShotPoint(elapsedMs: 6_500, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 350, temperatureHundredthsC: 9300, weightHundredthsGram: 140, brewing: true, beverageHundredthsGram: 140, beverageSource: .confirmed, beverageSegmentId: 1),
            ShotPoint(elapsedMs: 25_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 650, temperatureHundredthsC: 9300, weightHundredthsGram: 3_600, brewing: true, beverageHundredthsGram: 3_600, beverageSource: .confirmed, beverageSegmentId: 1),
        ]

        let segAnalysis = ShotPhysicsDiagnostics.analyze(points: segmentedPoints)
        #expect(segAnalysis.summary.hasScaleNetBeverageEvidence == true)
        #expect(segAnalysis.summary.firstDripSeconds == 6.0)
        // max(V_in) = 65.0 mL, finalNetBeverageG = 36.0 g -> 29.0 mL
        let retention = try #require(segAnalysis.summary.machinePlusPuckRetentionMl)
        #expect(abs(retention - 29.0) < 0.05)
    }

    // MARK: - 5. Software Water-Threshold Stage Transitions & 1:1 JSON Serialization

    @Test("estimatedStageTransitionsAndReadOnlyJSONMatchSummaryKeysOneToOne")
    func estimatedStageTransitionsAndReadOnlyJSONMatchSummaryKeysOneToOne() throws {
        let curve = CustomCurveDocument(
            id: "draft-22222222-2222-4222-8222-222222222222",
            name: "Two-Stage Test",
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150), // 0..15 mL
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450), // 15..60 mL
            ],
            totalWaterLimitMl: 60
        )
        let curveRef = ShotPhysicsCurveReference(customDocument: curve)

        // 0..4s: water 0..15 mL @ 3.0 bar; 4.5..20s: water 16..55 mL @ 9.0 bar with +1.0°C upward drift
        var points: [ShotPoint] = []
        for i in 0..<40 {
            let elapsedMs = Int64(i) * 500
            let isStage1 = i < 10
            let waterTenths = isStage1 ? (i * 15) : (150 + (i - 9) * 14)
            let pTenths = isStage1 ? 30 : 90
            let qTenths = isStage1 ? 15 : 22
            let tempHundredths = 9250 + i * 3 // steady rise ~ +1.17°C
            let bev = i >= 12 ? (i - 11) * 120 : 0
            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterTenths,
                    temperatureHundredthsC: tempHundredths,
                    weightHundredthsGram: bev,
                    brewing: true,
                    beverageHundredthsGram: bev,
                    beverageSource: .confirmed,
                    beverageSegmentId: 0
                )
            )
        }

        let analysis = ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef)
        #expect(analysis.summary.estimatedStageTransitions.count == 2)
        let s1 = analysis.summary.estimatedStageTransitions[0]
        let s2 = analysis.summary.estimatedStageTransitions[1]
        #expect(s1.stageIndex == 1)
        #expect(s1.estimationBasis == EstimatedStageTransition.softwareWaterThresholdBasis)
        #expect(s1.thresholdWaterMl == 15.0)
        #expect(s2.stageIndex == 2)
        #expect(s2.thresholdWaterMl == 60.0)
        #expect(s2.startSeconds > s1.endSeconds)
        #expect((s1.meanPressureBar ?? 0) < 4.0)
        #expect((s2.meanPressureBar ?? 0) > 8.5)

        // Verify DomainReadOnlyQuery.extractionHistory serializes exact 1:1 physicsDiagnostics block
        let obs = BrewJournalObservation(
            id: "shot-phys-1",
            curveId: curve.id,
            startedAtMs: Int64(Date().timeIntervalSince1970 * 1_000) - 30_000,
            endedAtMs: Int64(Date().timeIntervalSince1970 * 1_000) - 10_000,
            elapsedMs: 20_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3_600,
            slot: 7
        )
        let histJSON = DomainReadOnlyQuery.extractionHistory(
            entries: [BrewJournalEntry(observation: obs, notes: BrewJournalNotes())],
            curveDisplayNames: [curve.id: curve.name],
            physicsDiagnosticsByShotId: [obs.id: analysis.summary]
        )
        let histRoot = try parseJSONObject(histJSON)
        let items = try #require(histRoot["items"] as? [[String: Any]])
        let phys = try #require(items.first?[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])

        let expectedKeys: Set<String> = [
            ShotPhysicsSummary.JSONKey.firstDripSeconds,
            ShotPhysicsSummary.JSONKey.machinePlusPuckRetentionMl,
            ShotPhysicsSummary.JSONKey.meanPuckResistance,
            ShotPhysicsSummary.JSONKey.resistanceSlopePerSec,
            ShotPhysicsSummary.JSONKey.transientChannelSpikeCount,
            ShotPhysicsSummary.JSONKey.peakChannelSpikeSeconds,
            ShotPhysicsSummary.JSONKey.steadyStateTempMeanC,
            ShotPhysicsSummary.JSONKey.steadyStateTempDriftC,
            ShotPhysicsSummary.JSONKey.estimatedStageTransitions,
            ShotPhysicsSummary.JSONKey.hasScaleNetBeverageEvidence,
            ShotPhysicsSummary.JSONKey.effectiveSampleCount,
            ShotPhysicsSummary.JSONKey.caveat,
        ]
        #expect(Set(phys.keys) == expectedKeys)

        // Verify ExtractionSamplesProjection preserves fixed 12 columns AND embeds identical physicsDiagnostics
        let samplesJSON = ExtractionSamplesProjection.page(
            shotId: obs.id,
            points: points,
            offset: 0,
            limit: 500,
            curve: curveRef
        )
        let samplesRoot = try parseJSONObject(samplesJSON)
        let cols = try #require(samplesRoot["columns"] as? [String])
        #expect(cols.count == 12)
        let samplePhys = try #require(samplesRoot[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])
        #expect(Set(samplePhys.keys) == expectedKeys)
        #expect((samplePhys[ShotPhysicsSummary.JSONKey.firstDripSeconds] as? NSNumber)?.doubleValue
            == (phys[ShotPhysicsSummary.JSONKey.firstDripSeconds] as? NSNumber)?.doubleValue)
    }
}
