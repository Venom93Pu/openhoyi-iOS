import Foundation
import Testing
@testable import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("v0.13.0 LeverToAutoCurveFitter Deterministic Schema 4 Fitting")
struct LeverToAutoCurveFitterTests {

    private static let fixedDraftId = "draft-11111111-2222-4333-8444-555555555555"

    // MARK: - Helpers

    /// Verifies every hard protocol invariant required by Schema 4 & `0x02` hot-switch execution.
    private func assertProtocolValid(_ result: CurveFitResult) throws {
        try result.profile.validate()
        try result.document.validate()

        // Verify Schema 4 JSON encode/decode roundtrip
        let encoded = try result.document.encode()
        let decoded = try CustomCurveDocument.decode(encoded)
        #expect(decoded == result.document)
        #expect(result.document.isAdvancedMode)
        #expect(result.document.advancedProfile == result.profile)
        #expect(result.stageSpans.count == result.profile.stages.count)

        let safetyBudget = result.profile.totalSafetyWaterBudgetMl
        for (idx, span) in result.stageSpans.enumerated() {
            #expect(span.stageIndex == idx)
            #expect(span.stage == result.profile.stages[idx])
            #expect(span.endElapsedMs >= span.startElapsedMs)
            let params = try result.profile.buildStageParameters(
                stageIndex: idx,
                temperatureC: result.document.temperatureC,
                remainingSafetyWaterMl: safetyBudget
            )
            #expect(HotSwitchFramePolicy.permits(params))
        }

        // Verify strict monotonicity & >= 50 hundredths-g spacing across all `.weight` exits
        var previousWeight: Int?
        for stage in result.profile.stages where stage.exitType == .weight {
            #expect(stage.exitValue % 10 == 0)
            #expect((AdvancedCurveProfile.minWeightExitHundredthsGram...AdvancedCurveProfile.maxWeightExitHundredthsGram).contains(stage.exitValue))
            if let prev = previousWeight {
                #expect(stage.exitValue - prev >= AdvancedCurveProfile.minWeightExitHundredthsGram)
            }
            previousWeight = stage.exitValue
        }

        // Verify finite non-negative error metrics
        #expect(result.metrics.pressureRmseBar.isFinite && result.metrics.pressureRmseBar >= 0)
        #expect(result.metrics.peakPressureDeltaBar.isFinite && result.metrics.peakPressureDeltaBar >= 0)
        #expect(result.metrics.flowRmseMlPerSec.isFinite && result.metrics.flowRmseMlPerSec >= 0)
        #expect(CustomCurveDocument.temperatureRange.contains(result.metrics.inferredTemperatureC))
        #expect(result.metrics.inferredTemperatureC == result.document.temperatureC)
    }

    /// Builds a 150-point (30.0s @ 5 Hz) classic manual lever trajectory:
    /// - 0.0s .. 4.5s: 2.0 bar pre-infusion (flow 2.0 mL/s)
    /// - 4.5s .. 10.5s: 6.0s low-flow bloom soak (0.5 bar, 0.1 mL/s)
    /// - 10.5s .. 21.5s: 11.0s 8.6 bar steady main extraction (flow 1.8 mL/s)
    /// - 21.5s .. 30.0s: 8.5s lever-release pressure taper (8.6 -> 4.2 bar, steady ~1.9 mL/s)
    private func makeClassicLeverShotPoints(
        includeBeverageWeight: Bool,
        includeRawUnconfirmedScaleWeight: Bool = false,
        rawTempHundredthsC: Int = 9450,
        compensationTenthsC: Int? = 15
    ) -> [ShotPoint] {
        var points: [ShotPoint] = []
        points.reserveCapacity(150)

        var waterTenthsDouble = 0.0
        var beverageHundredthsDouble = 0.0

        for i in 0..<150 {
            let elapsedMs = Int64(i) * 200
            let sec = Double(elapsedMs) / 1_000.0
            let pTenths: Int
            let qTenths: Int
            let dripRateGramsPerSec: Double

            if sec < 4.5 {
                pTenths = 20
                qTenths = 20
                dripRateGramsPerSec = 0.0
            } else if sec < 10.5 {
                pTenths = 5
                qTenths = 1
                dripRateGramsPerSec = 0.05
            } else if sec < 21.5 {
                pTenths = 86
                qTenths = 18
                dripRateGramsPerSec = 1.85
            } else {
                let frac = min(max((sec - 21.5) / 8.5, 0.0), 1.0)
                let pBar = 8.6 - 4.4 * frac
                pTenths = Int((pBar * 10.0).rounded())
                qTenths = 19
                dripRateGramsPerSec = 1.95
            }

            if i > 0 {
                waterTenthsDouble += Double(qTenths) * 0.2
                beverageHundredthsDouble += dripRateGramsPerSec * 20.0
            }

            let netBeverage: Int? = includeBeverageWeight ? Int(beverageHundredthsDouble.rounded()) : nil
            let rawWeight: Int? = includeRawUnconfirmedScaleWeight
                ? 18_500 + Int(beverageHundredthsDouble.rounded())
                : netBeverage

            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: Int(waterTenthsDouble.rounded()),
                    temperatureHundredthsC: rawTempHundredthsC,
                    weightHundredthsGram: rawWeight,
                    brewing: true,
                    statusBits: 0x40,
                    beverageHundredthsGram: netBeverage,
                    beverageSource: includeBeverageWeight ? .confirmed : nil,
                    beverageSegmentId: includeBeverageWeight ? 1 : nil,
                    brewCompensationTenthsC: compensationTenthsC
                )
            )
        }
        return points
    }

    // MARK: - Test 1: Three Granularities on Scaled Lever Shot

    @Test("fitsScaledLeverShotAcrossAllThreeGranularities")
    func fitsScaledLeverShotAcrossAllThreeGranularities() throws {
        // Raw 94.5°C with 1.5°C compensation -> 93.0°C compensated brew temperature
        let points = makeClassicLeverShotPoints(
            includeBeverageWeight: true,
            rawTempHundredthsC: 9450,
            compensationTenthsC: 15
        )

        let simple = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "左拨杆神杯",
            granularity: .simple,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        let balanced = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "左拨杆神杯",
            granularity: .balanced,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        let detailed = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "左拨杆神杯",
            granularity: .detailed,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )

        // Determinism check: identical inputs produce identical output
        let balancedRepeat = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "左拨杆神杯",
            granularity: .balanced,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        #expect(balanced == balancedRepeat)

        // Granularity stage budgets
        #expect((3...4).contains(simple.profile.stages.count))
        #expect((5...8).contains(balanced.profile.stages.count))
        #expect(detailed.profile.stages.count <= 16)
        #expect(detailed.profile.stages.count >= balanced.profile.stages.count)

        for result in [simple, balanced, detailed] {
            try assertProtocolValid(result)
            #expect(result.degradedWithoutScale == false)
            #expect(result.metrics.usedScaleWeightExits == true)
            #expect(result.metrics.bloomStageCount >= 1)
            #expect(result.profile.hasBloom)
            #expect(result.profile.stages.last?.exitType == .weight)
            #expect((92...94).contains(result.metrics.inferredTemperatureC))
            #expect(result.metrics.sourceSampleCount == 150)

            let bloomStages = result.profile.stages.filter { $0.action == .bloom }
            #expect(!bloomStages.isEmpty)
            for bloom in bloomStages {
                #expect(bloom.targetTenths == 0)
                #expect(bloom.exitType == .time)
                #expect((1...120).contains(bloom.exitValue))
            }
        }

        // Finer granularity tracks measured pressure at least as tightly (within quantization tolerance)
        #expect(detailed.metrics.pressureRmseBar <= balanced.metrics.pressureRmseBar + 0.05)
        #expect(balanced.metrics.pressureRmseBar <= simple.metrics.pressureRmseBar + 0.15)
    }

    // MARK: - Test 2: Honest Degradation Without Scale Net Beverage Evidence

    @Test("degradesHonestlyWithoutScaleBeverageWeight")
    func degradesHonestlyWithoutScaleBeverageWeight() throws {
        // Case A: completely absent scale data
        let noScalePoints = makeClassicLeverShotPoints(
            includeBeverageWeight: false,
            includeRawUnconfirmedScaleWeight: false
        )
        let noScaleResult = try LeverToAutoCurveFitter.fit(
            points: noScalePoints,
            sourceName: "Unscaled Lever Shot",
            granularity: .balanced,
            localeIsZh: false,
            curveId: Self.fixedDraftId
        )

        try assertProtocolValid(noScaleResult)
        #expect(noScaleResult.degradedWithoutScale == true)
        #expect(noScaleResult.metrics.usedScaleWeightExits == false)
        #expect(noScaleResult.profile.requiresScale == false)
        #expect(noScaleResult.profile.stages.allSatisfy { $0.exitType == .water || $0.exitType == .time })
        #expect(noScaleResult.document.targetHundredthsGram == 0)

        // Case B: raw gross `weightHundredthsGram` present WITHOUT confirmed `beverageHundredthsGram`
        // Must NEVER fabricate net beverage weight or emit `.weight` exits!
        let unconfirmedGrossOnly = makeClassicLeverShotPoints(
            includeBeverageWeight: false,
            includeRawUnconfirmedScaleWeight: true
        )
        let grossOnlyResult = try LeverToAutoCurveFitter.fit(
            points: unconfirmedGrossOnly,
            sourceName: "Gross Scale Only",
            granularity: .balanced,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )

        try assertProtocolValid(grossOnlyResult)
        #expect(grossOnlyResult.degradedWithoutScale == true)
        #expect(grossOnlyResult.metrics.usedScaleWeightExits == false)
        #expect(grossOnlyResult.profile.requiresScale == false)
        #expect(grossOnlyResult.profile.stages.allSatisfy { $0.exitType == .water || $0.exitType == .time })
    }

    // MARK: - Test 3: Rejects Empty, Too Few, Too Short, or All-Zero Samples

    @Test("rejectsTooShortOrEmptySamples")
    func rejectsTooShortOrEmptySamples() {
        // Empty array
        #expect(throws: LeverToAutoCurveFitError.insufficientSamples) {
            _ = try LeverToAutoCurveFitter.fit(points: [], sourceName: "Empty")
        }

        // Only 5 points (< 6 required) even over 5 seconds
        let fivePoints: [ShotPoint] = (0..<5).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 1_000,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: idx * 20,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        #expect(throws: LeverToAutoCurveFitError.insufficientSamples) {
            _ = try LeverToAutoCurveFitter.fit(points: fivePoints, sourceName: "Five Points")
        }

        // 13 points spanning only 1200ms (< 2000ms required)
        let shortDuration: [ShotPoint] = (0..<13).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 100,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: idx * 2,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        #expect(throws: LeverToAutoCurveFitError.insufficientSamples) {
            _ = try LeverToAutoCurveFitter.fit(points: shortDuration, sourceName: "Short Shot")
        }

        // All-zero telemetry over 4 seconds (no hydraulic activity at all)
        let allZero: [ShotPoint] = (0..<21).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 200,
                pressureTenthsBar: 0,
                machineFlowTenthsMlPerSecond: 0,
                waterTenthsMl: 0,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: true
            )
        }
        #expect(throws: LeverToAutoCurveFitError.insufficientSamples) {
            _ = try LeverToAutoCurveFitter.fit(points: allZero, sourceName: "All Zero")
        }

        // Non-brewing tail points excluded -> remaining brewing points < 6
        let mostlyNonBrewing: [ShotPoint] = (0..<20).map { idx in
            ShotPoint(
                elapsedMs: Int64(idx) * 200,
                pressureTenthsBar: 90,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: idx * 4,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: nil,
                brewing: idx < 4
            )
        }
        #expect(throws: LeverToAutoCurveFitError.insufficientSamples) {
            _ = try LeverToAutoCurveFitter.fit(points: mostlyNonBrewing, sourceName: "Non Brewing")
        }
    }

    // MARK: - Test 4: Clamps Extreme Pressures, Flows, and Temperatures

    @Test("clampsExtremePressuresFlowsAndTemperaturesWithinProtocolBounds")
    func clampsExtremePressuresFlowsAndTemperaturesWithinProtocolBounds() throws {
        // High extreme: 14.5 bar spike, 15.0 mL/s flow surge, 110°C boiler temp, plus 0.4 bar extreme low tail
        var highPoints: [ShotPoint] = []
        var waterHigh = 0
        for i in 0..<80 {
            let elapsedMs = Int64(i) * 200
            let sec = Double(elapsedMs) / 1_000.0
            let pTenths: Int
            let qTenths: Int
            if sec < 5.0 {
                pTenths = 145 // 14.5 bar -> must clamp to 120
                qTenths = 150 // 15.0 mL/s -> must clamp to 100 if flow
            } else if sec < 11.0 {
                pTenths = 135 - Int(((sec - 5.0) / 6.0) * 60.0)
                qTenths = 140
            } else {
                pTenths = 4 // 0.4 bar extreme low (terminal, non-bloom) -> must clamp to 10
                qTenths = 12
            }
            waterHigh += max(1, qTenths / 5)
            highPoints.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterHigh,
                    temperatureHundredthsC: 11_000, // 110°C -> must clamp to 105°C
                    weightHundredthsGram: nil,
                    brewing: true
                )
            )
        }

        let highResult = try LeverToAutoCurveFitter.fit(
            points: highPoints,
            sourceName: "Extreme High",
            granularity: .balanced,
            localeIsZh: false,
            curveId: Self.fixedDraftId
        )
        try assertProtocolValid(highResult)
        #expect(highResult.document.temperatureC == 105)
        for stage in highResult.profile.stages {
            switch stage.action {
            case .pressureConstant, .pressureFollow:
                #expect((10...120).contains(stage.targetTenths))
            case .flow:
                #expect((10...100).contains(stage.targetTenths))
            case .bloom:
                #expect(stage.targetTenths == 0)
            }
        }

        // Low temperature extreme: 60°C -> must clamp to 75°C, with 0.4 bar low pressure throughout
        var lowPoints: [ShotPoint] = []
        for i in 0..<50 {
            lowPoints.append(
                ShotPoint(
                    elapsedMs: Int64(i) * 200,
                    pressureTenthsBar: 4, // 0.4 bar
                    machineFlowTenthsMlPerSecond: 15, // high flow so NOT bloom
                    waterTenthsMl: i * 3,
                    temperatureHundredthsC: 6_000, // 60°C -> must clamp to 75°C
                    weightHundredthsGram: nil,
                    brewing: true
                )
            )
        }

        let lowResult = try LeverToAutoCurveFitter.fit(
            points: lowPoints,
            sourceName: "Extreme Low",
            granularity: .simple,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        try assertProtocolValid(lowResult)
        #expect(lowResult.document.temperatureC == 75)
        for stage in lowResult.profile.stages where stage.action.isPressure {
            #expect(stage.targetTenths == 10)
        }
    }

    // MARK: - Test 5: Long Bloom Clamping (<= 120s) & Monotonic Weight Spacing (>= 50)

    @Test("handlesMonotonicWeightSpacingAndBloomTimeBounds")
    func handlesMonotonicWeightSpacingAndBloomTimeBounds() throws {
        // Construct a shot with:
        // - 0s .. 4s: 2.5 bar wet (net weight 0 g)
        // - 4s .. 184s: 180s ultra-long low-flow bloom (P = 0.4 bar, Q = 0.1 mL/s) -> must clamp <= 120s
        // - 184s .. 190s: 8.5 bar stage 1 (net weight rises 0.0 -> 10.0 g)
        // - 190s .. 194s: 6.5 bar stage 2 (tiny +0.2 g delta: 10.0 -> 10.2 g)
        // - 194s .. 198s: 4.5 bar stage 3 (tiny +0.2 g delta: 10.2 -> 10.4 g)
        // - 198s .. 206s: 3.0 bar finish (net weight rises 10.4 -> 36.0 g)
        var points: [ShotPoint] = []
        var waterTenths = 0

        // Helper to append segment samples at 1.0s cadence (every 1000ms) for 0..206s
        for sec in 0...206 {
            let elapsedMs = Int64(sec) * 1_000
            let pTenths: Int
            let qTenths: Int
            let netWeightHundredths: Int

            if sec < 4 {
                pTenths = 25
                qTenths = 18
                netWeightHundredths = 0
            } else if sec < 184 {
                pTenths = 4
                qTenths = 1
                netWeightHundredths = 0
            } else if sec < 190 {
                pTenths = 85
                qTenths = 18
                let frac = Double(sec - 184) / 6.0
                netWeightHundredths = Int((1_000.0 * frac).rounded())
            } else if sec < 194 {
                pTenths = 65
                qTenths = 12
                let frac = Double(sec - 190) / 4.0
                netWeightHundredths = 1_000 + Int((20.0 * frac).rounded()) // +0.2g
            } else if sec < 198 {
                pTenths = 45
                qTenths = 10
                let frac = Double(sec - 194) / 4.0
                netWeightHundredths = 1_020 + Int((20.0 * frac).rounded()) // +0.2g
            } else {
                pTenths = 30
                qTenths = 22
                let frac = Double(sec - 198) / 8.0
                netWeightHundredths = 1_040 + Int((2_560.0 * frac).rounded()) // -> 36.0g
            }

            if sec > 0 {
                waterTenths += qTenths
            }

            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterTenths,
                    temperatureHundredthsC: 9300,
                    weightHundredthsGram: netWeightHundredths,
                    brewing: true,
                    statusBits: 0x40,
                    beverageHundredthsGram: netWeightHundredths,
                    beverageSource: .confirmed,
                    beverageSegmentId: 1
                )
            )
        }

        let result = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "Long Bloom Micro Delta",
            granularity: .balanced,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )

        try assertProtocolValid(result)
        #expect(result.degradedWithoutScale == false)
        #expect(result.metrics.bloomStageCount >= 1)

        // Bloom duration must be clamped <= 120s (and exact 120s for a 180s bloom)
        let bloomStages = result.profile.stages.filter { $0.action == .bloom }
        #expect(!bloomStages.isEmpty)
        for bloom in bloomStages {
            #expect(bloom.exitType == .time)
            #expect(bloom.exitValue <= 120)
            #expect(bloom.exitValue == 120)
        }

        // All emitted `.weight` exits must be strictly monotonic with >= 50 hundredths-g spacing
        let weightExits = result.profile.stages.filter { $0.exitType == .weight }.map(\.exitValue)
        #expect(!weightExits.isEmpty)
        #expect(result.profile.stages.last?.exitType == .weight)
        for i in 1..<weightExits.count {
            #expect(weightExits[i] - weightExits[i - 1] >= 50)
        }
    }

    // MARK: - Additional Edge Cases: Exact 2.0s Bloom, Terminal Tail, Action Classification, Hard Cap 20

    @Test("detectsExactTwoSecondNonTerminalBloomAndExcludesTerminalDepressurizationTail")
    func detectsExactTwoSecondNonTerminalBloomAndExcludesTerminalDepressurizationTail() throws {
        // 0..3.0s: 2.0 bar wet; 3.0..5.0s: exact 2.0s bloom; 5.0..15.0s: 8.5 bar main;
        // 15.0..19.0s: 4.0s terminal low-flow depressurization (MUST NOT become `.bloom`)
        var points: [ShotPoint] = []
        var water = 0
        for i in 0..<96 {
            let elapsedMs = Int64(i) * 200 // 0.0s .. 19.0s
            let pTenths: Int
            let qTenths: Int
            if elapsedMs < 3_000 {
                pTenths = 20
                qTenths = 20
            } else if elapsedMs < 5_000 {
                pTenths = 5
                qTenths = 1
            } else if elapsedMs < 15_000 {
                pTenths = 85
                qTenths = 18
            } else {
                pTenths = 3
                qTenths = 1
            }
            if i > 0 { water += max(0, qTenths / 5) }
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

        let result = try LeverToAutoCurveFitter.fit(
            points: points,
            sourceName: "Exact 2s Bloom",
            granularity: .balanced,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        try assertProtocolValid(result)

        let blooms = result.profile.stages.filter { $0.action == .bloom }
        #expect(blooms.count == 1)
        #expect(blooms.first?.exitValue == 2)
        // Terminal stage MUST NOT be `.bloom`
        #expect(result.profile.stages.last?.action != .bloom)
    }

    @Test("classifiesTailFlowAndPressureFollowStagesAndEnforcesHardCap20")
    func classifiesTailFlowAndPressureFollowStagesAndEnforcesHardCap20() throws {
        // Case A: Declining pressure with eroding rising flow -> `.pressureFollow`
        var followPoints: [ShotPoint] = []
        var waterA = 0
        for i in 0..<80 {
            let elapsedMs = Int64(i) * 200 // 0..15.8s
            let sec = Double(elapsedMs) / 1_000.0
            let pTenths: Int
            let qTenths: Int
            if sec < 6.0 {
                pTenths = 90
                qTenths = 16
            } else {
                let frac = (sec - 6.0) / 10.0
                pTenths = Int((90.0 - 50.0 * frac).rounded()) // -0.5 bar/s
                qTenths = Int((16.0 + 24.0 * frac).rounded()) // high CV(Q) >= CV(P)
            }
            if i > 0 { waterA += max(1, qTenths / 5) }
            followPoints.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterA,
                    temperatureHundredthsC: 9300,
                    weightHundredthsGram: nil,
                    brewing: true
                )
            )
        }
        let followResult = try LeverToAutoCurveFitter.fit(
            points: followPoints,
            sourceName: "Declining Pressure Follow",
            granularity: .simple,
            localeIsZh: false,
            curveId: Self.fixedDraftId
        )
        try assertProtocolValid(followResult)
        #expect(followResult.profile.stages.contains { $0.action == .pressureFollow })

        // Case B: Pathological 12 alternating bloom/pump cycles (25 blocks) -> hard cap <= 16 (and <= 20)
        var alternating: [ShotPoint] = []
        var waterB = 0
        for sec in 0..<75 {
            let inBloom = (sec % 6) >= 3 && sec < 72
            let pTenths = inBloom ? 4 : 85
            let qTenths = inBloom ? 1 : 18
            waterB += qTenths
            alternating.append(
                ShotPoint(
                    elapsedMs: Int64(sec) * 1_000,
                    pressureTenthsBar: pTenths,
                    machineFlowTenthsMlPerSecond: qTenths,
                    waterTenthsMl: waterB,
                    temperatureHundredthsC: 9300,
                    weightHundredthsGram: nil,
                    brewing: true
                )
            )
        }
        let cappedResult = try LeverToAutoCurveFitter.fit(
            points: alternating,
            sourceName: "Alternating Cycles",
            granularity: .detailed,
            localeIsZh: true,
            curveId: Self.fixedDraftId
        )
        try assertProtocolValid(cappedResult)
        #expect(cappedResult.profile.stages.count <= 16)
        #expect(cappedResult.profile.stages.count <= AdvancedCurveProfile.maxStages)

        // Case C: Invalid curveId surfaces `.invalidFittedProfile` cleanly
        do {
            _ = try LeverToAutoCurveFitter.fit(
                points: followPoints,
                sourceName: "Bad ID",
                granularity: .simple,
                localeIsZh: true,
                curveId: "not-a-valid-draft-id"
            )
            Issue.record("Expected invalidFittedProfile for invalid draft ID")
        } catch LeverToAutoCurveFitError.invalidFittedProfile {
            // Expected
        }
    }
}
