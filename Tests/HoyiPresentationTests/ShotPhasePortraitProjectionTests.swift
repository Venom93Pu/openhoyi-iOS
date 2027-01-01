import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation

@Suite("v0.13.0 ShotPhasePortraitProjection")
struct ShotPhasePortraitProjectionTests {

    // MARK: - 1. Smoothed Trajectory + Raw Scrub Readouts + Spikes + Stage Bands

    @Test("projectsSmoothedTrajectoryWhilePreservingRawScrubValuesAndSpikes")
    func projectsSmoothedTrajectoryWhilePreservingRawScrubValuesAndSpikes() throws {
        var points: [ShotPoint] = []
        var waterTenths = 0

        for i in 0..<150 {
            let elapsedMs = Int64(i) * 100 // 0.0s .. 14.9s
            let pTenths: Int
            let qTenths: Int
            let lever: Int

            if i < 15 {
                // Sub-threshold pre-infusion (< 1.5 bar)
                pTenths = 8 + (i % 2) // 0.8 / 0.9 bar raw ripple
                qTenths = 30
                lever = 25
            } else if i < 70 {
                // Steady main extraction with intentional 0.1-step ripple so smoothed != raw
                pTenths = (i % 2 == 0) ? 90 : 93 // 9.0 / 9.3 bar
                qTenths = (i % 2 == 0) ? 18 : 20 // 1.8 / 2.0 mL/s
                lever = 80
            } else if i < 82 {
                // Sudden transient channeling spike: P drops 9.0 -> 6.5 bar, Q surges 1.8 -> 4.4 mL/s
                let frac = Double(i - 70) / 12.0
                pTenths = Int((90.0 - 25.0 * frac).rounded())
                qTenths = Int((18.0 + 26.0 * frac).rounded())
                lever = 85
            } else {
                // Post-channel degraded plateau
                pTenths = 65
                qTenths = 42
                lever = 60
            }

            waterTenths += max(1, qTenths / 10)
            let netBeverage = i >= 20 ? (i - 19) * 28 : nil
            let rawWeight = 15_000 + (netBeverage ?? 0)

            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterTenths,
                    temperatureHundredthsC: 9_300,
                    weightHundredthsGram: rawWeight,
                    brewing: true,
                    statusBits: 0x40,
                    beverageHundredthsGram: netBeverage,
                    beverageSource: netBeverage != nil ? .confirmed : nil,
                    beverageSegmentId: netBeverage != nil ? 1 : nil,
                    leverOpeningPercent: lever
                )
            )
        }

        let stageMarkers: [ShotStageMarker] = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: "Pre-infusion"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 1_500, summary: "Ramp"),
            ShotStageMarker(stageNumber: 3, elapsedMs: 6_000, summary: "Main"),
            ShotStageMarker(stageNumber: 4, elapsedMs: 10_000, summary: "Decline"),
            ShotStageMarker(stageNumber: 5, elapsedMs: 13_000, summary: "Finish"),
        ]

        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        let projection = ShotPhasePortraitProjection.build(
            points: points,
            analysis: analysis,
            stageMarkers: stageMarkers
        )

        #expect(projection.points.count == points.count)
        #expect(projection.isoResistanceLines == [2.0, 4.0, 6.0, 10.0])
        #expect(projection.maxPressureAxis == 12.0)
        #expect(projection.maxFlowAxis >= 4.0)
        #expect(projection.maxFlowAxis >= 4.4) // must cover the 4.4 mL/s surge

        // Verify smoothed values follow analysis.series AND raw unsmoothed values are preserved verbatim
        for idx in points.indices {
            let projected = projection.points[idx]
            let raw = points[idx]
            let phys = analysis.series[idx]

            #expect(projected.elapsedMs == raw.elapsedMs)
            #expect(projected.smoothedPressureBar == phys.smoothedPressureBar)
            #expect(projected.smoothedWaterFlowMlPerSec == phys.smoothedWaterFlowMlPerSec)
            #expect(projected.rawPressureBar == Double(raw.pressureTenthsBar) / 10.0)
            #expect(projected.rawWaterFlowMlPerSec == Double(raw.machineFlowTenthsMlPerSecond) / 10.0)
            #expect(projected.leverOpeningPercent == raw.leverOpeningPercent)
            #expect(projected.weightGrams == raw.weightHundredthsGram.map { Double($0) / 100.0 })
            #expect(projected.beverageGrams == raw.beverageHundredthsGram.map { Double($0) / 100.0 })
            #expect(projected.inEffectiveZone == phys.inEffectiveZone)
            #expect(projected.resistanceBarPerMlS == phys.puckResistanceBarPerMlS)
            #expect(projected.isChannelSpike == phys.isChannelSpike)
            #expect((0...3).contains(projected.stageBand))
        }

        // Pre-infusion sub-threshold points stay outside effective zone with nil resistance
        #expect(projection.points[5].inEffectiveZone == false)
        #expect(projection.points[5].resistanceBarPerMlS == nil)
        #expect(projection.points[5].beverageGrams == nil)
        #expect(projection.points[5].weightGrams == 150.0) // does NOT fabricate beverageGrams from weightGrams

        // Effective zone points carry positive finite resistance
        let effectivePt = projection.points[40]
        #expect(effectivePt.inEffectiveZone == true)
        let rVal = try #require(effectivePt.resistanceBarPerMlS)
        #expect(rVal.isFinite && rVal > 0.0)

        // At least one channel spike marked matching analysis
        let spikePoints = projection.points.filter(\.isChannelSpike)
        #expect(spikePoints.count == analysis.summary.transientChannelSpikeCount)
        #expect(!spikePoints.isEmpty)

        // Stage marker band mapping (1->0, 2->1, 3->2, 4->3, 5->0 wrap)
        #expect(projection.points[5].stageBand == 0)
        #expect(projection.points[20].stageBand == 1)
        #expect(projection.points[65].stageBand == 2)
        #expect(projection.points[110].stageBand == 3)
        #expect(projection.points[140].stageBand == 0)
    }

    // MARK: - 2. Empty, Single-Point, and Sub-Threshold Safety (Zero NaN / Divide-by-Zero)

    @Test("handlesEmptySinglePointAndSubThresholdSamplesWithoutNaN")
    func handlesEmptySinglePointAndSubThresholdSamplesWithoutNaN() {
        // Case A: Empty input
        let emptyAnalysis = ShotPhysicsDiagnostics.analyze(points: [])
        let emptyProjection = ShotPhasePortraitProjection.build(points: [], analysis: emptyAnalysis)
        #expect(emptyProjection.points.isEmpty)
        #expect(emptyProjection.maxFlowAxis >= 4.0 && emptyProjection.maxFlowAxis.isFinite)
        #expect(emptyProjection.maxPressureAxis == 12.0)
        #expect(emptyProjection.isoResistanceLines == [2.0, 4.0, 6.0, 10.0])
        #expect(emptyProjection.nearestIndex(forElapsedMs: 1_000) == nil)
        #expect(emptyProjection.nearestIndex(forNormalizedX: 0.5) == nil)
        #expect(emptyProjection.nearestIndex(forPlotPoint: 2.0, pressureBar: 9.0) == nil)

        // Case B: Single zero point
        let singlePoint = [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 0,
                machineFlowTenthsMlPerSecond: 0,
                waterTenthsMl: 0,
                temperatureHundredthsC: 9_200,
                weightHundredthsGram: nil,
                brewing: true
            ),
        ]
        let singleAnalysis = ShotPhysicsDiagnostics.analyze(points: singlePoint)
        let singleProjection = ShotPhasePortraitProjection.build(points: singlePoint, analysis: singleAnalysis)
        #expect(singleProjection.points.count == 1)
        #expect(singleProjection.maxFlowAxis >= 4.0 && singleProjection.maxFlowAxis.isFinite)
        #expect(singleProjection.maxPressureAxis == 12.0)
        #expect(singleProjection.points[0].smoothedPressureBar.isFinite)
        #expect(singleProjection.points[0].smoothedWaterFlowMlPerSec.isFinite)
        #expect(singleProjection.points[0].inEffectiveZone == false)
        #expect(singleProjection.points[0].resistanceBarPerMlS == nil)
        #expect(singleProjection.points[0].stageBand == 0)
        #expect(singleProjection.nearestIndex(forElapsedMs: 5_000) == 0)
        #expect(singleProjection.nearestIndex(forNormalizedX: 0.5) == 0)
        #expect(singleProjection.nearestIndex(forNormalizedX: .nan) == nil)
        #expect(singleProjection.nearestIndex(forNormalizedX: .infinity) == nil)

        // Case C: All points below effective zone (< 1.5 bar, < 0.3 mL/s)
        let subThreshold: [ShotPoint] = (0..<12).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 250,
                pressureTenthsBar: 8, // 0.8 bar < 1.5 bar
                machineFlowTenthsMlPerSecond: 1, // 0.1 mL/s < 0.3 mL/s
                waterTenthsMl: i * 2,
                temperatureHundredthsC: 9_250,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let subAnalysis = ShotPhysicsDiagnostics.analyze(points: subThreshold)
        let subProjection = ShotPhasePortraitProjection.build(points: subThreshold, analysis: subAnalysis)
        #expect(subProjection.points.count == 12)
        #expect(subProjection.maxFlowAxis >= 4.0 && subProjection.maxFlowAxis.isFinite)
        #expect(subProjection.maxPressureAxis == 12.0)
        for pt in subProjection.points {
            #expect(pt.smoothedPressureBar.isFinite)
            #expect(pt.smoothedWaterFlowMlPerSec.isFinite)
            #expect(pt.rawPressureBar.isFinite)
            #expect(pt.rawWaterFlowMlPerSec.isFinite)
            #expect(pt.inEffectiveZone == false)
            #expect(pt.resistanceBarPerMlS == nil)
            #expect(pt.isChannelSpike == false)
            #expect((0...3).contains(pt.stageBand))
        }
        // Chronological quartile fallback distributes bands across 0...3
        #expect(subProjection.points.first?.stageBand == 0)
        #expect(subProjection.points.last?.stageBand == 3)
    }

    // MARK: - 3. Bidirectional Elapsed-Time & Normalized-X Snapping

    @Test("snapsNearestIndexBidirectionallyByElapsedMs")
    func snapsNearestIndexBidirectionallyByElapsedMs() throws {
        let timestamps: [Int64] = [0, 500, 1_500, 4_000, 10_000]
        let points: [ShotPoint] = timestamps.enumerated().map { idx, ms in
            ShotPoint(
                elapsedMs: ms,
                pressureTenthsBar: 20 + idx * 18,
                machineFlowTenthsMlPerSecond: 10 + idx * 5,
                waterTenthsMl: idx * 40,
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        let projection = ShotPhasePortraitProjection.build(points: points, analysis: analysis)

        // Exact hits
        #expect(projection.nearestIndex(forElapsedMs: 0) == 0)
        #expect(projection.nearestIndex(forElapsedMs: 500) == 1)
        #expect(projection.nearestIndex(forElapsedMs: 1_500) == 2)
        #expect(projection.nearestIndex(forElapsedMs: 4_000) == 3)
        #expect(projection.nearestIndex(forElapsedMs: 10_000) == 4)

        // Nearest neighbors & boundary clamps (including Int64 extremes without overflow)
        #expect(projection.nearestIndex(forElapsedMs: -500) == 0)
        #expect(projection.nearestIndex(forElapsedMs: Int64.min) == 0)
        #expect(projection.nearestIndex(forElapsedMs: 1_200) == 2)
        #expect(projection.nearestIndex(forElapsedMs: 2_600) == 2)
        #expect(projection.nearestIndex(forElapsedMs: 2_900) == 3)
        #expect(projection.nearestIndex(forElapsedMs: 25_000) == 4)
        #expect(projection.nearestIndex(forElapsedMs: Int64.max) == 4)

        // Normalized X scrub maps across timeline span [0, 10_000] and round-trips cleanly with video elapsedMs
        #expect(projection.nearestIndex(forNormalizedX: -0.5) == 0)
        #expect(projection.nearestIndex(forNormalizedX: 0.0) == 0)
        #expect(projection.nearestIndex(forNormalizedX: 0.15) == 2)
        #expect(projection.nearestIndex(forNormalizedX: 0.40) == 3)
        #expect(projection.nearestIndex(forNormalizedX: 1.0) == 4)
        #expect(projection.nearestIndex(forNormalizedX: 1.5) == 4)

        for idx in projection.points.indices {
            let elapsed = projection.points[idx].elapsedMs
            let roundTripped = try #require(projection.nearestIndex(forElapsedMs: elapsed))
            #expect(roundTripped == idx)
        }

        // 2D plot point lookup finds nearest (Q, P) coordinate
        let targetPt = projection.points[3]
        let plotHit = projection.nearestIndex(
            forPlotPoint: targetPt.smoothedWaterFlowMlPerSec,
            pressureBar: targetPt.smoothedPressureBar
        )
        #expect(plotHit == 3)
        #expect(projection.normalizedX(forElapsedMs: 4_000) == 0.4)
    }

    // MARK: - 4. Curve Stage Transitions, Iso-Resistance Rays & Mismatched Analysis Safety

    @Test("usesEstimatedStageTransitionsClipsIsoRaysAndSurvivesMismatchedAnalysis")
    func usesEstimatedStageTransitionsClipsIsoRaysAndSurvivesMismatchedAnalysis() throws {
        // High-flow shot (6.2 mL/s) to verify dynamic maxFlowAxis expansion and fixed 12.0 bar ceiling
        let points: [ShotPoint] = (0..<20).map { i in
            ShotPoint(
                elapsedMs: Int64(i) * 500,
                pressureTenthsBar: i < 8 ? 30 : 85,
                machineFlowTenthsMlPerSecond: i < 4 ? 62 : 22, // 6.2 mL/s burst
                waterTenthsMl: (i + 1) * 20, // 2..40 mL
                temperatureHundredthsC: 9_300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        let curveRef = ShotPhysicsCurveReference(
            curveId: "curve-two-stage",
            stages: [
                ShotPhysicsCurveStageSpec(
                    stageIndex: 1,
                    controlMode: "pressure",
                    targetValue: 3.0,
                    stageWaterMl: 16.0,
                    cumulativeWaterThresholdMl: 16.0
                ),
                ShotPhysicsCurveStageSpec(
                    stageIndex: 2,
                    controlMode: "pressure",
                    targetValue: 8.5,
                    stageWaterMl: 24.0,
                    cumulativeWaterThresholdMl: 40.0
                ),
            ]
        )
        let analysis = ShotPhysicsDiagnostics.analyze(points: points, curve: curveRef)
        let projection = ShotPhasePortraitProjection.build(points: points, analysis: analysis)

        #expect(projection.maxPressureAxis == 12.0)
        #expect(projection.maxFlowAxis > 6.2)
        #expect(projection.points.first?.stageBand == 0)
        #expect(projection.points.last?.stageBand == 1)

        // Verify iso-resistance rays stay within plot bounds and satisfy P = R * Q
        let rays = projection.isoResistanceRays
        #expect(rays.count == 4)
        for ray in rays {
            #expect(ray.endFlowMlPerSec > 0 && ray.endFlowMlPerSec <= projection.maxFlowAxis + 1e-9)
            #expect(ray.endPressureBar > 0 && ray.endPressureBar <= projection.maxPressureAxis + 1e-9)
            #expect(abs(ray.endPressureBar - ray.resistanceBarPerMlS * ray.endFlowMlPerSec) < 1e-6)
        }

        // Duplicate timestamps in a manually constructed mismatched ShotPhysicsAnalysis must never trap
        let dupSeriesPoint = ShotPhysicsSeriesPoint(
            elapsedMs: 0,
            smoothedPressureBar: 3.0,
            smoothedWaterFlowMlPerSec: 2.0,
            inEffectiveZone: true,
            puckResistanceBarPerMlS: 1.5,
            conductanceMlSPerBar: 0.66,
            conductanceDerivative: nil,
            isChannelSpike: false
        )
        let mismatchedAnalysis = ShotPhysicsAnalysis(
            summary: analysis.summary,
            series: [dupSeriesPoint, dupSeriesPoint]
        )
        let safeProjection = ShotPhasePortraitProjection.build(points: points, analysis: mismatchedAnalysis)
        #expect(safeProjection.points.count == points.count)
        #expect(safeProjection.points[0].inEffectiveZone == true)
        #expect(safeProjection.points[1].inEffectiveZone == false)
    }
}
