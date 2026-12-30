import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation

@Suite("M5a 1€ Filter Display Smoother, 6-Curve Shared Flow Axis, Theme & Island Filtering")
struct M5aOneEuroChartSmootherTests {
    private func makePoint(
        ms: Int64,
        weightHundredths: Int? = nil,
        waterFlowTenths: Int = 20,
        pressureTenths: Int = 90,
        waterTenths: Int? = nil,
        brewing: Bool? = true
    ) -> ShotPoint {
        ShotPoint(
            elapsedMs: ms,
            pressureTenthsBar: pressureTenths,
            machineFlowTenthsMlPerSecond: waterFlowTenths,
            waterTenthsMl: waterTenths ?? Int(ms / 50),
            temperatureHundredthsC: 9_300,
            weightHundredthsGram: weightHundredths,
            scaleFlowHundredths: nil,
            brewing: brewing,
            statusBits: brewing == true ? 0x40 : 0x60
        )
    }

    private func diffStd(_ values: [Double]) -> Double {
        guard values.count >= 2 else { return 0.0 }
        let diffs = zip(values, values.dropFirst()).map { $1 - $0 }
        let mean = diffs.reduce(0.0, +) / Double(diffs.count)
        let variance = diffs.map { ($0 - mean) * ($0 - mean) }.reduce(0.0, +) / Double(diffs.count)
        return sqrt(variance)
    }

    private func firstCrossingMs(points: [ShotPoint], values: [Double?], threshold: Double) -> Double {
        for i in 1..<points.count {
            guard let a = values[i - 1], let b = values[i] else { continue }
            if a < threshold && b >= threshold && b > a {
                let frac = (threshold - a) / (b - a)
                return Double(points[i - 1].elapsedMs) + frac * Double(points[i].elapsedMs - points[i - 1].elapsedMs)
            }
        }
        return .infinity
    }

    // MARK: - PR #378 Matrix: 1€ Filter Core & Real-Time Cup/Water/Pressure Pipelines

    @Test("oneEuroFilterIronsSteadyMicroJitterWhileTrackingSharpStepsRapidly")
    func oneEuroFilterIronsSteadyMicroJitterWhileTrackingSharpStepsRapidly() {
        var filter = OneEuroChartDisplaySmoother.OneEuroFilter(
            minCutoffHz: 0.20,
            beta: 0.90,
            dCutoffHz: 0.50
        )

        // 1) Steady-state 2.0 +/- 0.20 alternating micro-jitter at 5 Hz
        let steadyRaw = (0...30).map { i in 2.0 + (i % 2 == 0 ? 0.20 : -0.20) }
        let steadyOut = steadyRaw.enumerated().map { idx, value in
            filter.filter(timeMs: Int64(idx) * 200, raw: value)
        }
        let rawStd = diffStd(Array(steadyRaw.dropFirst(5)))
        let outStd = diffStd(Array(steadyOut.dropFirst(5)))
        #expect(outStd < rawStd * 0.35)

        // 2) Sharp step transition 2.0 -> 5.0 opens adaptive cutoff rapidly
        filter.reset()
        let stepRaw = Array(repeating: 2.0, count: 10) + Array(repeating: 5.0, count: 10)
        let stepOut = stepRaw.enumerated().map { idx, value in
            filter.filter(timeMs: Int64(idx) * 200, raw: value)
        }
        // Within 3 frames (600 ms) of step, adaptive cutoff converges > 85% of the jump (> 4.55)
        #expect(stepOut[12] > 4.55)
        #expect(abs((stepOut.last ?? 0.0) - 5.0) < 0.05)
    }

    @Test("liveCupFlowRecoversExactLinearRampSuppressesSpikesAndIsStrictlyPrefixInvariant")
    func liveCupFlowRecoversExactLinearRampSuppressesSpikesAndIsStrictlyPrefixInvariant() throws {
        let points: [ShotPoint] = (0...40).map { i in
            let ms = Int64(i) * 200
            var w = Int((2.0 * (Double(ms) / 1_000.0) * 100.0).rounded())
            if i == 18 { w += 110 } // +1.10 g cup bump
            if i == 28 { w -= 70 }  // -0.70 g sudden dip
            return makePoint(ms: ms, weightHundredths: w)
        }

        let full = OneEuroChartDisplaySmoother.liveCupFlow(points)
        #expect(full.count == points.count)

        // Strict 100% prefix invariance: already-drawn curves are NEVER retroactively modified.
        for k in 1...points.count {
            let prefix = OneEuroChartDisplaySmoother.liveCupFlow(Array(points.prefix(k)))
            #expect(prefix == Array(full.prefix(k)), "Prefix invariance violated at k=\(k)")
        }

        // Exact linear ramp frames before spike recover exact 2.0 g/s.
        for i in 2...17 {
            let val = try #require(full[i])
            #expect(abs(val - 2.0) < 0.001)
        }

        let legacy = CupFlowProjection.values(points)
        let legacySpikePeak = legacy[17...24].compactMap { $0 }.max() ?? 0.0
        let smoothSpikePeak = full[17...24].compactMap { $0 }.max() ?? 0.0
        #expect(smoothSpikePeak < legacySpikePeak - 0.7)

        // No 1 s echo crater after spike exits window
        let legacyEchoMin = legacy[20...25].compactMap { $0 }.min() ?? 0.0
        let smoothEchoMin = full[20...25].compactMap { $0 }.min() ?? 0.0
        #expect(smoothEchoMin > 1.80)
        #expect(smoothEchoMin > legacyEchoMin + 0.55)
    }

    @Test("liveCupFlowIronsSteadyMicroJitterAndKeepsLowLagOnFirstDropRamp")
    func liveCupFlowIronsSteadyMicroJitterAndKeepsLowLagOnFirstDropRamp() {
        // 1) Pure steady-state 2.0 g/s with realistic 0.1 g quantization + beat jitter
        let steadyPoints: [ShotPoint] = (0...60).map { i in
            let ms = Int64(i) * 200
            let jitter = 0.09 * sin(Double(i) * 2.31) + 0.07 * sin(Double(i) * 1.47)
            let w = Int(((2.0 * (Double(ms) / 1_000.0) + jitter) * 10.0).rounded()) * 10
            return makePoint(ms: ms, weightHundredths: w)
        }
        let legacySteady = CupFlowProjection.values(steadyPoints).dropFirst(6).compactMap { $0 }
        let smoothSteady = OneEuroChartDisplaySmoother.liveCupFlow(steadyPoints).dropFirst(6).compactMap { $0 }
        #expect(diffStd(smoothSteady) < diffStd(legacySteady) * 0.45)

        // 2) First-drop ramp (0 -> 2.4 g/s) keeps low lag relative to legacy 1.0 s two-point diff
        func trueFlow(_ tSec: Double) -> Double {
            if tSec < 3.0 { return 0.0 }
            let rise = 1.0 / (1.0 + exp(-1.2 * (tSec - 6.5)))
            let peak = 0.55 * exp(-0.5 * ((tSec - 14.0) / 3.0) * ((tSec - 14.0) / 3.0))
            return 1.9 * rise + peak * rise
        }

        var rampPoints: [ShotPoint] = []
        var wAcc = 0.0
        for i in 0...100 {
            let ms = Int64(i) * 200
            if i > 0 {
                wAcc += 0.5 * (trueFlow(Double(i - 1) * 0.2) + trueFlow(Double(i) * 0.2)) * 0.2
            }
            rampPoints.append(makePoint(ms: ms, weightHundredths: Int((wAcc * 100.0).rounded())))
        }
        let legRamp = CupFlowProjection.values(rampPoints)
        let newRamp = OneEuroChartDisplaySmoother.liveCupFlow(rampPoints)
        let legCrossMs = firstCrossingMs(points: rampPoints, values: legRamp, threshold: 1.0)
        let newCrossMs = firstCrossingMs(points: rampPoints, values: newRamp, threshold: 1.0)
        #expect(newCrossMs <= legCrossMs + 120.0)
    }

    @Test("liveCupFlowTracksChannelingStepAndResetsAcrossSegmentBoundaries")
    func liveCupFlowTracksChannelingStepAndResetsAcrossSegmentBoundaries() throws {
        var points: [ShotPoint] = []
        var w = 0.0
        for i in 0...45 {
            let ms = Int64(i) * 200
            let pause = (22...25).contains(i)
            let rate: Double
            if pause {
                rate = 0.0
            } else if i < 12 {
                rate = 0.6
            } else if i < 22 {
                rate = 4.2 // sudden channeling surge
            } else {
                rate = 1.8 // post-pause fresh segment
            }
            if i > 0 { w += rate * 0.2 }
            points.append(makePoint(ms: ms, weightHundredths: Int((w * 100.0).rounded()), brewing: !pause))
        }

        let flow = OneEuroChartDisplaySmoother.liveCupFlow(points)
        let channelingValue = try #require(flow[17])
        #expect(channelingValue > 3.7)

        for i in 22...25 {
            #expect(flow[i] == nil)
        }

        let settledPostPause = try #require(flow[32])
        #expect(abs(settledPostPause - 1.8) < 0.05)
    }

    @Test("liveWaterFlowIronsPumpRippleInterceptsSpikesSnapsStopToZeroAndResetsAtSegmentBoundaries")
    func liveWaterFlowIronsPumpRippleInterceptsSpikesSnapsStopToZeroAndResetsAtSegmentBoundaries() throws {
        var points: [ShotPoint] = []
        for i in 0...14 {
            let ripple = (i % 2 == 0) ? 27 : 23 // 2.7 / 2.3 mL/s pump ripple
            points.append(makePoint(ms: Int64(i) * 200, waterFlowTenths: ripple))
        }
        points.append(makePoint(ms: 3_000, waterFlowTenths: 60)) // +3.5 mL/s air-bubble spike
        points.append(makePoint(ms: 3_200, waterFlowTenths: 25))
        points.append(makePoint(ms: 3_400, waterFlowTenths: 4))  // -2.1 mL/s Hall dropout
        points.append(makePoint(ms: 3_600, waterFlowTenths: 25))
        points.append(makePoint(ms: 3_800, waterFlowTenths: 0, brewing: false)) // bloom pause -> nil + reset
        points.append(makePoint(ms: 4_000, waterFlowTenths: 55, brewing: true)) // fresh segment starts raw 5.5
        points.append(makePoint(ms: 4_200, waterFlowTenths: 55, brewing: true))
        points.append(makePoint(ms: 4_400, waterFlowTenths: 0, brewing: true))  // pump stop frame 1
        points.append(makePoint(ms: 4_600, waterFlowTenths: 0, brewing: true))  // pump stop frame 2 -> confirmed 0.0
        points.append(makePoint(ms: 4_800, waterFlowTenths: 0, brewing: true))

        let smoothed = OneEuroChartDisplaySmoother.liveWaterFlow(points)

        // Strict 100% prefix invariance
        for k in 1...points.count {
            #expect(OneEuroChartDisplaySmoother.liveWaterFlow(Array(points.prefix(k))) == Array(smoothed.prefix(k)))
        }

        // Steady-state 0.4 mL/s pump ripple ironed smooth
        let rawRippleStd = diffStd(points[2...14].map { Double($0.machineFlowTenthsMlPerSecond) / 10.0 })
        let smoothRippleStd = diffStd(smoothed[2...14].compactMap { $0 })
        #expect(smoothRippleStd < rawRippleStd * 0.50)

        // Upward bubble spike & downward Hall dropout heavily suppressed
        #expect(try #require(smoothed[15]) < 3.4)
        #expect(try #require(smoothed[17]) > 1.8)

        // Pause resets state -> nil; next segment starts raw 5.5 with 0 lag
        #expect(smoothed[19] == nil)
        #expect(abs(try #require(smoothed[20]) - 5.5) < 0.001)

        // Confirmed 2-frame pump stop snaps cleanly to exact 0.0
        #expect(abs(try #require(smoothed[23]) - 0.0) < 0.001)
        #expect(abs(try #require(smoothed[24]) - 0.0) < 0.001)
    }

    @Test("livePressureUltraLightOneEuroSmoothsPlateauRipplePreservesCornersAndIsPrefixInvariant")
    func livePressureUltraLightOneEuroSmoothsPlateauRipplePreservesCornersAndIsPrefixInvariant() {
        let segment: [ChartValue] = (0...35).map { i in
            let ms = Int64(i) * 200
            let v: Double
            if i <= 10 {
                v = Double(i) * 0.9
            } else if i <= 30 {
                v = 9.0 + (i % 2 == 0 ? 0.15 : -0.15)
            } else {
                v = 0.0
            }
            return ChartValue(elapsedMs: ms, value: v)
        }
        let pauseMs = Set((31...35).map { Int64($0) * 200 })
        let smoothed = OneEuroChartDisplaySmoother.livePressureSegment(segment, pauseBaselineMs: pauseMs)

        // Prefix invariance
        for k in 1...segment.count {
            #expect(
                OneEuroChartDisplaySmoother.livePressureSegment(Array(segment.prefix(k)), pauseBaselineMs: pauseMs)
                    == Array(smoothed.prefix(k))
            )
        }

        // Plateau vibration micro-fuzz reduced
        let rawPlateauStd = diffStd(segment[12...30].map(\.value))
        let smoothPlateauStd = diffStd(smoothed[12...30].map(\.value))
        #expect(smoothPlateauStd < rawPlateauStd * 0.70)

        // Ramp stays sharp & pause baseline edge snaps cleanly to 0.0
        #expect(smoothed[10].value > 8.4)
        #expect(abs(smoothed[31].value) < 0.001)

        // Sparse 1 Hz segments pass untouched
        let oneHz = (0...10).map { i in ChartValue(elapsedMs: Int64(i) * 1_000, value: 6.0 + Double(i) * 0.1) }
        #expect(OneEuroChartDisplaySmoother.prepareLiveRenderSegment(oneHz, metric: .pressure) == oneHz)
    }

    @Test("prepareLiveRenderSegmentThinsDenseSteadyKnotsWhilePreservingTipAndCorners")
    func prepareLiveRenderSegmentThinsDenseSteadyKnotsWhilePreservingTipAndCorners() {
        let dense: [ChartValue] = (0...40).map { i in
            let ms = Int64(i) * 200
            let v = i < 20 ? 2.0 : (i == 20 ? 3.4 : 3.5)
            return ChartValue(elapsedMs: ms, value: v)
        }
        let thinned = OneEuroChartDisplaySmoother.prepareLiveRenderSegment(dense, metric: .flow)
        #expect(thinned.count < dense.count)
        #expect(thinned.first == dense.first)
        #expect(thinned.last == dense.last)
        #expect(thinned.contains { $0.elapsedMs == 4_000 })

        let cubics = MonotoneCubicSpline.cubics(
            points: thinned.map { MonotoneCubicPoint(x: Double($0.elapsedMs), y: $0.value) }
        )
        #expect(cubics.count == thinned.count - 1)
    }

    @Test("staticZeroPhaseSmoothingHasZeroPeakShiftRejectsSpikesAndPreservesExtrema")
    func staticZeroPhaseSmoothingHasZeroPeakShiftRejectsSpikesAndPreservesExtrema() throws {
        let raw: [ChartValue] = (0...100).map { i in
            let ms = Int64(i) * 200
            let dt = (Double(ms) - 10_000.0) / 2_000.0
            var v = 2.5 * exp(-0.5 * dt * dt)
            if ms == 6_000 { v += 2.0 }
            return ChartValue(elapsedMs: ms, value: v)
        }

        let smoothedNoDec = OneEuroChartDisplaySmoother.smoothStaticSegment(raw, metric: .flow, decimate: false)
        #expect(smoothedNoDec.count == raw.count)
        let peakNoDec = try #require(smoothedNoDec.max(by: { $0.value < $1.value }))
        #expect(peakNoDec.elapsedMs == 10_000)
        let spikeSample = try #require(smoothedNoDec.first { $0.elapsedMs == 6_000 })
        #expect(spikeSample.value < 0.7)

        let decimated = OneEuroChartDisplaySmoother.smoothStaticSegment(raw, metric: .flow, decimate: true)
        #expect(decimated.count < raw.count)
        #expect(decimated.first?.elapsedMs == raw.first?.elapsedMs)
        #expect(decimated.last?.elapsedMs == raw.last?.elapsedMs)
        #expect(decimated.max(by: { $0.value < $1.value })?.elapsedMs == 10_000)
        #expect(zip(decimated, decimated.dropFirst()).allSatisfy { $1.elapsedMs - $0.elapsedMs <= OneEuroChartDisplaySmoother.staticMaxDecimationGapMs })

        // Sparse 1 Hz fixture segments keep exact vertex count
        let sparseOneHz = (0...14).map { i in ChartValue(elapsedMs: Int64(i) * 1_000, value: 9.0) }
        #expect(OneEuroChartDisplaySmoother.smoothStaticSegment(sparseOneHz, metric: .pressure).count == sparseOneHz.count)

        let cubics = MonotoneCubicSpline.cubics(
            points: decimated.map { MonotoneCubicPoint(x: Double($0.elapsedMs), y: $0.value) }
        )
        #expect(cubics.count == decimated.count - 1)
    }

    @Test("bridgeShortDisplayGapsMergesUpTo1500MsAndStrictlyBreaksAt1501MsAndBrewingPause")
    func bridgeShortDisplayGapsMergesUpTo1500MsAndStrictlyBreaksAt1501MsAndBrewingPause() throws {
        // 1) Continuous 5 Hz brewing with occasional transient scale dropouts -> merges to 1 segment
        let missingIndices: Set<Int> = [67, 230, 231, 294, 299]
        let continuous: [ShotPoint] = (0...320).map { i in
            let ms = Int64(i) * 200
            let weight = missingIndices.contains(i) ? nil : Int((2.0 * (Double(ms) / 1_000.0) * 100.0).rounded())
            return makePoint(ms: ms, weightHundredths: weight, brewing: true)
        }
        let proj = try LiveChartProjection.build(points: continuous, liveFlow: true, includeLiveWeight: true)
        #expect(proj.nonBrewingBreakMs.isEmpty)
        let rawFlowSegs = try #require(proj.series(for: .flow)?.current)
        #expect(rawFlowSegs.count >= 4)

        let bridged = OneEuroChartDisplaySmoother.bridgeShortDisplayGaps(
            rawFlowSegs,
            nonBrewingBreakMs: proj.nonBrewingBreakMs
        )
        #expect(bridged.count == 1)
        let merged = try #require(bridged.first)
        #expect(zip(merged, merged.dropFirst()).allSatisfy { $1.elapsedMs > $0.elapsedMs })
        let smoothed = OneEuroChartDisplaySmoother.smoothStaticSegment(merged, metric: .flow)
        let cubics = MonotoneCubicSpline.cubics(
            points: smoothed.map { MonotoneCubicPoint(x: Double($0.elapsedMs), y: $0.value) }
        )
        #expect(cubics.count == smoothed.count - 1)

        // Exact boundary: 1500 ms bridges; 1501 ms stays strictly disconnected
        let exact1500 = [[ChartValue(elapsedMs: 1_000, value: 2.0)], [ChartValue(elapsedMs: 2_500, value: 2.1)]]
        #expect(OneEuroChartDisplaySmoother.bridgeShortDisplayGaps(exact1500).count == 1)
        let over1500 = [[ChartValue(elapsedMs: 1_000, value: 2.0)], [ChartValue(elapsedMs: 2_501, value: 2.1)]]
        #expect(OneEuroChartDisplaySmoother.bridgeShortDisplayGaps(over1500).count == 2)

        // 2) Bloom/pause (brewing == false) NEVER bridges even across an 800 ms gap
        let withShortPause: [ShotPoint] = [
            makePoint(ms: 0, weightHundredths: 0, brewing: true),
            makePoint(ms: 200, weightHundredths: 40, brewing: true),
            makePoint(ms: 400, weightHundredths: 80, brewing: true),
            makePoint(ms: 600, weightHundredths: 120, brewing: true),
            makePoint(ms: 800, weightHundredths: 120, brewing: false), // pause boundary
            makePoint(ms: 1_000, weightHundredths: 120, brewing: true),
            makePoint(ms: 1_200, weightHundredths: 160, brewing: true),
            makePoint(ms: 1_400, weightHundredths: 200, brewing: true),
            makePoint(ms: 1_600, weightHundredths: 240, brewing: true),
        ]
        let pauseProj = try LiveChartProjection.build(points: withShortPause, liveFlow: true, includeLiveWeight: true)
        #expect(pauseProj.nonBrewingBreakMs == [800])
        let flowSegs = try #require(pauseProj.series(for: .flow)?.current)
        #expect(flowSegs.count == 2)
        let bridgedAcrossPause = OneEuroChartDisplaySmoother.bridgeShortDisplayGaps(
            flowSegs,
            nonBrewingBreakMs: pauseProj.nonBrewingBreakMs
        )
        #expect(bridgedAcrossPause.count == 2)

        // 3) Prolonged scale disconnect (> 1500 ms) remains disconnected
        let prolonged: [ShotPoint] = (0...30).map { i in
            let ms = Int64(i) * 200
            let weight = (10...21).contains(i) ? nil : Int((2.0 * (Double(ms) / 1_000.0) * 100.0).rounded())
            return makePoint(ms: ms, weightHundredths: weight, brewing: true)
        }
        let discProj = try LiveChartProjection.build(points: prolonged, liveFlow: true, includeLiveWeight: true)
        let discSegs = try #require(discProj.series(for: .flow)?.current)
        #expect(discSegs.count == 2)
        #expect(
            OneEuroChartDisplaySmoother.bridgeShortDisplayGaps(
                discSegs,
                nonBrewingBreakMs: discProj.nonBrewingBreakMs
            ).count == 2
        )
    }

    @Test("pureDisplayRedLinesToggleOffPassthroughAndLeverOpeningExemption")
    func pureDisplayRedLinesToggleOffPassthroughAndLeverOpeningExemption() throws {
        let rawPoints: [ShotPoint] = [
            makePoint(ms: 0, weightHundredths: 0, waterFlowTenths: 20, pressureTenths: 88, waterTenths: 0),
            makePoint(ms: 200, weightHundredths: 40, waterFlowTenths: 62, pressureTenths: 91, waterTenths: 4),
            makePoint(ms: 400, weightHundredths: 80, waterFlowTenths: 20, pressureTenths: 89, waterTenths: 8),
        ]

        // 1) Raw pressure in LiveChartProjection stays 100% raw measured even when smoothing is ON.
        let smoothProj = try LiveChartProjection.build(
            points: rawPoints,
            liveFlow: true,
            includeLiveWeight: true,
            smoothingPolicy: ChartDisplaySmoother.policy(adaptiveSmoothingEnabled: true)
        )
        let projPressure = try #require(smoothProj.series(for: .pressure)?.current.first).map(\.value)
        #expect(projPressure == [8.8, 9.1, 8.9])

        // 2) CSV export stays 100% unaltered raw observations regardless of smoothing policy.
        let csvLines = ShotCsvExporter.formatCSV(rawPoints)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n")
        #expect(csvLines.count == 4)
        #expect(String(csvLines[2]) == "0.20,9.10,6.20,0.40,,93.0")

        // 3) Toggle OFF (`RawChartDisplaySmoother`) passes raw waterFlow, legacy CupFlowProjection,
        //    pressure segments, static segments, and gaps straight through without modification.
        let rawPolicy = ChartDisplaySmoother.policy(adaptiveSmoothingEnabled: false)
        #expect(rawPolicy.isEnabled == false)
        #expect(rawPolicy.liveCupFlow(rawPoints) == CupFlowProjection.values(rawPoints))
        #expect(rawPolicy.liveWaterFlow(rawPoints) == [2.0, 6.2, 2.0])

        let sampleSeg = [
            ChartValue(elapsedMs: 0, value: 1.0),
            ChartValue(elapsedMs: 200, value: 5.0),
            ChartValue(elapsedMs: 400, value: 1.0),
        ]
        #expect(rawPolicy.livePressureSegment(sampleSeg) == sampleSeg)
        #expect(rawPolicy.prepareLiveRenderSegment(sampleSeg, metric: .pressure) == sampleSeg)
        #expect(rawPolicy.smoothStaticSegment(sampleSeg, metric: .flow) == sampleSeg)
        let twoSegs = [[ChartValue(elapsedMs: 0, value: 2.0)], [ChartValue(elapsedMs: 400, value: 2.0)]]
        #expect(rawPolicy.bridgeShortDisplayGaps(twoSegs).count == 2)

        // 4) Left-lever `.leverOpening` is NEVER filtered by 1€ or zero-phase Gaussian even when ON.
        let smoothPolicy = ChartDisplaySmoother.policy(adaptiveSmoothingEnabled: true)
        #expect(smoothPolicy.isEnabled == true)
        let leverSeg = (0...30).map { i in
            ChartValue(elapsedMs: Int64(i) * 200, value: i == 15 ? 85.0 : 35.0)
        }
        #expect(smoothPolicy.prepareLiveRenderSegment(leverSeg, metric: .leverOpening) == leverSeg)
        #expect(smoothPolicy.smoothStaticSegment(leverSeg, metric: .leverOpening, decimate: true) == leverSeg)
    }

    // MARK: - SharedFlowAxis, DualFlowColumnLayout, FixedChartAxes & ChartSeriesSelection

    @Test("sharedFlowAxisFourModesFixedAxisFocusCycleAndLeverExclusion")
    func sharedFlowAxisFourModesFixedAxisFocusCycleAndLeverExclusion() throws {
        // Fixed axis contract: shared right flow axis 0–5 step 1
        #expect(SharedFlowAxis.fixedAxis == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 5), step: 1))
        #expect(FixedChartAxes.axis(for: .waterFlow) == SharedFlowAxis.fixedAxis)
        #expect(FixedChartAxes.axis(for: .flow) == SharedFlowAxis.fixedAxis)
        #expect(FixedChartAxes.axis(for: .pressure) == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 15), step: 3))
        #expect(FixedChartAxes.axis(for: .water) == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20))
        #expect(FixedChartAxes.axis(for: .temperature) == ChartAxisScale.YAxis(range: ChartRange(low: 80, high: 100), step: 5))
        #expect(FixedChartAxes.axis(for: .yield) == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 60), step: 10))
        #expect(FixedChartAxes.axis(for: .leverOpening) == ChartAxisScale.YAxis(range: ChartRange(low: 0, high: 100), step: 20))
        #expect(FixedChartAxes.defaultAdaptiveSmoothing == true)
        #expect(FixedChartAxes.adaptiveSmoothingKey == "adaptive_smoothing")

        // Dual-flow focus cycle: WATER_FLOW -> FLOW -> nil -> WATER_FLOW
        #expect(SharedFlowAxis.nextDualFocus(nil) == .waterFlow)
        #expect(SharedFlowAxis.nextDualFocus(.pressure) == .waterFlow)
        #expect(SharedFlowAxis.nextDualFocus(.waterFlow) == .flow)
        #expect(SharedFlowAxis.nextDualFocus(.flow) == nil)
        #expect(SharedFlowAxis.rangeSlotMetric(.waterFlow) == .flow)
        #expect(SharedFlowAxis.rangeSlotMetric(.pressure) == .pressure)

        // Dual-flow area suppression when unfocused
        #expect(SharedFlowAxis.shouldSuppressDualFlowAreaFill(mode: .dual, focusedMetric: nil) == true)
        #expect(SharedFlowAxis.shouldSuppressDualFlowAreaFill(mode: .dual, focusedMetric: .pressure) == true)
        #expect(SharedFlowAxis.shouldSuppressDualFlowAreaFill(mode: .dual, focusedMetric: .waterFlow) == false)
        #expect(SharedFlowAxis.shouldSuppressDualFlowAreaFill(mode: .dual, focusedMetric: .flow) == false)
        #expect(SharedFlowAxis.shouldSuppressDualFlowAreaFill(mode: .waterOnly, focusedMetric: nil) == false)

        // Build full 6+1 live data and verify all 4 SharedFlowAxis modes + collapsed axisColumns
        let pts: [ShotPoint] = [
            makePoint(ms: 0, weightHundredths: 0, waterFlowTenths: 22),
            makePoint(ms: 500, weightHundredths: 100, waterFlowTenths: 24),
            makePoint(ms: 1_000, weightHundredths: 200, waterFlowTenths: 25),
        ]
        let fullData = try LiveChartProjection.build(
            points: pts,
            liveFlow: true,
            includeLiveWeight: true,
            fixedLiveAxes: true,
            visibleLiveMetrics: Set(LiveChartMetric.selectableLiveMetrics),
            includeLeverOpening: true,
            leverOpeningProvider: { _ in 68.0 }
        )

        // Mode .dual collapses WATER_FLOW + FLOW into ONE right axis column and excludes .leverOpening
        #expect(SharedFlowAxis.mode(data: fullData) == .dual)
        let dualCols = SharedFlowAxis.axisColumns(data: fullData)
        #expect(dualCols.left == [.temperature, .pressure])
        #expect(dualCols.right == [.waterFlow, .water])
        #expect(!dualCols.left.contains(.leverOpening))
        #expect(!dualCols.right.contains(.leverOpening))
        #expect(!dualCols.right.contains(.flow)) // collapsed onto single shared flow column

        // Dynamic shared flow axis shares identical range & step between .waterFlow and .flow,
        // and includes .yield in right column when beverage data is present.
        let ptsWithYield: [ShotPoint] = [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 35, waterTenthsMl: 0, temperatureHundredthsC: 9_300, weightHundredthsGram: 0, brewing: true, statusBits: 0x40, beverageHundredthsGram: 0, beverageSource: .confirmed, beverageSegmentId: 0),
            ShotPoint(elapsedMs: 500, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 38, waterTenthsMl: 18, temperatureHundredthsC: 9_300, weightHundredthsGram: 100, brewing: true, statusBits: 0x40, beverageHundredthsGram: 100, beverageSource: .confirmed, beverageSegmentId: 0),
            ShotPoint(elapsedMs: 1_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 40, waterTenthsMl: 38, temperatureHundredthsC: 9_300, weightHundredthsGram: 200, brewing: true, statusBits: 0x40, beverageHundredthsGram: 200, beverageSource: .confirmed, beverageSegmentId: 0),
        ]
        let dynamicDual = try LiveChartProjection.build(
            points: ptsWithYield,
            liveFlow: true,
            includeLiveWeight: true,
            fixedLiveAxes: false,
            visibleLiveMetrics: [.pressure, .water, .waterFlow, .flow, .temperature, .yield]
        )
        let wfSeries = try #require(dynamicDual.series(for: .waterFlow))
        let cupSeries = try #require(dynamicDual.series(for: .flow))
        #expect(wfSeries.range == cupSeries.range)
        #expect(wfSeries.step == cupSeries.step)
        #expect(SharedFlowAxis.axisColumns(data: dynamicDual).right == [.waterFlow, .yield, .water])

        // Mode .waterOnly when .flow filtered out or unavailable without scale data
        let waterOnlyData = SharedFlowAxis.filterVisible(
            data: fullData,
            visibleMetrics: [.pressure, .waterFlow],
            liveChart: true
        )
        #expect(SharedFlowAxis.mode(data: waterOnlyData) == .waterOnly)
        #expect(SharedFlowAxis.axisColumns(data: waterOnlyData).right == [.waterFlow])

        // No-scale cup falls back from .dual to .waterOnly when .flow unavailable or historicalSnapshot
        let noScalePts: [ShotPoint] = [
            makePoint(ms: 0, weightHundredths: nil, waterFlowTenths: 20),
            makePoint(ms: 500, weightHundredths: nil, waterFlowTenths: 22),
        ]
        let noScaleData = try LiveChartProjection.build(
            points: noScalePts,
            liveFlow: true,
            includeLiveWeight: true,
            fixedLiveAxes: true
        )
        #expect(SharedFlowAxis.mode(data: noScaleData, unavailableMetrics: [.flow]) == .waterOnly)
        #expect(SharedFlowAxis.mode(data: noScaleData, historicalSnapshot: true) == .waterOnly)

        // Mode .cupOnly when .waterFlow filtered out
        let cupOnlyData = SharedFlowAxis.filterVisible(
            data: fullData,
            visibleMetrics: [.pressure, .flow],
            liveChart: true
        )
        #expect(SharedFlowAxis.mode(data: cupOnlyData) == .cupOnly)
        #expect(SharedFlowAxis.axisColumns(data: cupOnlyData).right == [.flow])

        // Mode .none when neither flow metric is visible
        let noFlowData = SharedFlowAxis.filterVisible(
            data: fullData,
            visibleMetrics: [.pressure, .water],
            liveChart: true
        )
        #expect(SharedFlowAxis.mode(data: noFlowData) == .none)
        #expect(SharedFlowAxis.axisColumns(data: noFlowData).right == [.water])

        // Format range checks
        let dualText = SharedFlowAxis.formatFlowRange(
            data: fullData,
            mode: .dual,
            metric: .waterFlow,
            missingText: "—"
        ) { String(format: "%.0f", $0) }
        #expect(dualText == "0–5 mL/s · g/s")

        // DualFlowColumnLayout alignment math
        #expect(DualFlowColumnLayout.units == ["mL/s", "g/s"])
        let lockedWidth = DualFlowColumnLayout.lockedUnitColumnWidth { $0 == "mL/s" ? 31.2 : 24.0 }
        #expect(lockedWidth == 32)
        #expect(DualFlowColumnLayout.numberRightEdge(rowContentWidth: 100, unitGap: 6, lockedUnitWidth: lockedWidth) == 62)
        #expect(DualFlowColumnLayout.numberRightEdge(rowContentWidth: 20, unitGap: 6, lockedUnitWidth: lockedWidth) == 0)

        // ChartSeriesSelection decode / toggle / N/6 vs N/7 & lever key exclusion
        #expect(ChartSeriesSelection.defaults == [.pressure, .water, .flow, .temperature])
        #expect(ChartSeriesSelection.decode(nil) == ChartSeriesSelection.defaults)
        #expect(ChartSeriesSelection.decode(["UNKNOWN_KEY"]) == ChartSeriesSelection.defaults)
        #expect(ChartSeriesSelection.decode(["WATER_FLOW", "FLOW"]) == [.waterFlow, .flow])

        let single: Set<LiveChartMetric> = [.pressure]
        #expect(ChartSeriesSelection.toggle(single, metric: .pressure) == [.pressure]) // never empties last curve
        let added = ChartSeriesSelection.toggle(single, metric: .waterFlow)
        #expect(added == [.pressure, .waterFlow])
        #expect(ChartSeriesSelection.toggle(added, metric: .waterFlow) == [.pressure])

        let frac6 = ChartSeriesSelection.selectorFraction(selected: ChartSeriesSelection.defaults, leverAvailable: false, leverVisible: true)
        #expect(frac6.visible == 4 && frac6.total == 6)
        let frac7On = ChartSeriesSelection.selectorFraction(selected: ChartSeriesSelection.defaults, leverAvailable: true, leverVisible: true)
        #expect(frac7On.visible == 5 && frac7On.total == 7)
        let frac7Off = ChartSeriesSelection.selectorFraction(selected: ChartSeriesSelection.defaults, leverAvailable: true, leverVisible: false)
        #expect(frac7Off.visible == 4 && frac7Off.total == 7)

        let axisMap: [LiveChartMetric: Double] = [.pressure: 10, .waterFlow: 5, .leverOpening: 100]
        let filteredAxisMap = ChartSeriesSelection.filterAxisKeys(
            axisMap,
            visible: [.pressure, .waterFlow, .leverOpening]
        )
        #expect(filteredAxisMap == [.pressure: 10, .waterFlow: 5])
    }

    // MARK: - Layer-1 HoyiThemeTokens & Layer-2 ChartThemeTokens

    @Test("themeTokensLockWaterFlowLeverOpeningAndWarmGoldAcrossAllPalettes")
    func themeTokensLockWaterFlowLeverOpeningAndWarmGoldAcrossAllPalettes() {
        for palette in AppThemePalette.allCases {
            let studioLight = HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: palette, interfaceStyle: .studio))
            let studioDark = HoyiThemeTokens.resolve(AppAppearance(dark: true, palette: palette, interfaceStyle: .studio))
            let classicLight = HoyiThemeTokens.resolve(AppAppearance(dark: false, palette: palette, interfaceStyle: .classic))
            let classicDark = HoyiThemeTokens.resolve(AppAppearance(dark: true, palette: palette, interfaceStyle: .classic))

            // Layer-1 new locked tokens
            #expect(studioLight.waterFlow.rawValue == "#00758F")
            #expect(studioDark.waterFlow.rawValue == "#4AC3D4")
            #expect(classicLight.waterFlow.rawValue == "#007796")
            #expect(classicDark.waterFlow.rawValue == "#33C9E8")

            #expect(studioLight.leverOpening.rawValue == "#1C1C21")
            #expect(studioDark.leverOpening.rawValue == "#EEEEF4")
            #expect(classicLight.leverOpening.rawValue == "#1C1C21")
            #expect(classicDark.leverOpening.rawValue == "#EEEEF4")

            #expect(studioLight.warmGold.rawValue == "#C97A10")
            #expect(studioDark.warmGold.rawValue == "#F5B23E")
            #expect(classicLight.warmGold.rawValue == "#C97A10")
            #expect(classicDark.warmGold.rawValue == "#F5B23E")

            // Existing immutable tokens remain untouched
            #expect(studioLight.alarm.rawValue == "#D9413C")
            #expect(studioDark.stop.rawValue == "#CF403D")
            #expect(studioLight.flow.rawValue == "#087A78")
            #expect(studioDark.flow.rawValue == "#83D6D0")
        }

        // Layer-2 ChartThemeTokens 4-quadrant palette & CurveEditorPalette cyan alignment
        #expect(ChartThemeTokens.liveMetricColor(for: .waterFlow, studio: true, dark: false).rawValue == "#00758F")
        #expect(ChartThemeTokens.liveMetricColor(for: .waterFlow, studio: true, dark: true).rawValue == "#4AC3D4")
        #expect(ChartThemeTokens.liveMetricColor(for: .waterFlow, studio: false, dark: false).rawValue == "#007796")
        #expect(ChartThemeTokens.liveMetricColor(for: .waterFlow, studio: false, dark: true).rawValue == "#33C9E8")
        #expect(ChartThemeTokens.liveMetricColor(for: .leverOpening, studio: true, dark: false).rawValue == "#1C1C21")
        #expect(ChartThemeTokens.liveMetricColor(for: .leverOpening, studio: true, dark: true).rawValue == "#EEEEF4")
        #expect(ChartThemeTokens.resolve(studio: true, dark: false).livePlotFrame == nil)
        #expect(ChartThemeTokens.resolve(studio: false, dark: false).livePlotFrame?.rawValue == "#EAEEF4")

        let editorLight = ChartThemeTokens.CurveEditorPalette.resolve(dark: false)
        let editorDark = ChartThemeTokens.CurveEditorPalette.resolve(dark: true)
        #expect(editorLight.flowFill.rawValue == "#00758F")
        #expect(editorLight.flowInk.rawValue == "#006880")
        #expect(editorLight.flowTint.rawValue == "#E4F4F8")
        #expect(editorDark.flowFill.rawValue == "#006A82")
        #expect(editorDark.flowInk.rawValue == "#4AC3D4")
        #expect(editorDark.flowTint.rawValue == "#143139")
    }

    // MARK: - #371 ExtractionIslandPolicy Quiet Non-Safety Suppression

    @Test("extractionIslandSuppressesQuietSettingAndSleepWhilePreservingSafetyKinds")
    func extractionIslandSuppressesQuietSettingAndSleepWhilePreservingSafetyKinds() {
        let settingHidden = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                genericWriteUnknown: true,
                unknownDetail: "setting",
                unknownKind: .setting
            )
        )
        #expect(settingHidden.items.isEmpty)
        #expect(settingHidden.preferredHeightPt == 0)

        let sleepHidden = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                genericWriteUnknown: true,
                unknownDetail: "sleep",
                unknownKind: .sleep
            )
        )
        #expect(sleepHidden.items.isEmpty)
        #expect(sleepHidden.preferredHeightPt == 0)

        let preheatVisible = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                preheatRecoveryUnknown: true,
                unknownDetail: "preheat dropped",
                unknownKind: .preheat
            )
        )
        #expect(preheatVisible.items.count == 1)
        if case .unknownWrite(let isPreheat, _, let kind) = preheatVisible.primaryPill {
            #expect(isPreheat == true)
            #expect(kind == .preheat)
        } else {
            Issue.record("Expected P2 unknownWrite(.preheat) capsule")
        }

        let genericVisible = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                genericWriteUnknown: true,
                unknownDetail: "shot or corrupted record",
                unknownKind: .generic
            )
        )
        #expect(genericVisible.items.count == 1)
        if case .unknownWrite(let isPreheat, _, let kind) = genericVisible.primaryPill {
            #expect(isPreheat == false)
            #expect(kind == .generic)
        } else {
            Issue.record("Expected P2 unknownWrite(.generic) capsule")
        }

        // Default nil unknownKind preserves safety fallback (.preheat / .generic)
        let nilKindGeneric = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(running: true, genericWriteUnknown: true)
        )
        #expect(nilKindGeneric.primaryPill?.priority == .p2UnknownWrite)
    }
}
