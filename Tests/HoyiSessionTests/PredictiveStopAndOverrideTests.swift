import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("M7 Brew Control — Predictive Stop, One-Shot Overrides & Drip Observer")
struct PredictiveStopAndOverrideTests {
    // MARK: - Helpers

    private func makeFactoryCurve(
        id: String = "factory-v3-001",
        temperatureC: Int = 93,
        flowMl: Int = 60,
        weightTenthsGram: Int = 360,
        compensationTenthsGram: Int = 15
    ) -> FactoryCurve {
        FactoryCurve(
            id: id,
            category: "medium",
            name: "Classic 9 Bar",
            tips: "Balanced espresso",
            iconPath: "classic",
            flowMl: flowMl,
            weightTenthsGram: weightTenthsGram,
            weightCompensationTenthsGram: compensationTenthsGram,
            preinfusionSeconds: 3,
            temperatureC: temperatureC,
            pressureLogic: false,
            variableFlowLogic: false,
            segmentCount: 2,
            targets: [30, 90, 0, 0],
            segmentFlowMl: [15, flowMl - 15, 0, 0],
            firstDurationSeconds: 5
        )
    }

    private func makeCustomCurve(
        id: String = "draft-11111111-2222-3333-4444-555555555555",
        temperatureC: Int = 92,
        targetHundredthsGram: Int = 3_600,
        compensationHundredthsGram: Int = 150,
        stage1WaterTenths: Int = 150,
        stage2WaterTenths: Int = 450,
        totalWaterLimitMl: Int? = 65
    ) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: "My Custom Espresso",
            temperatureC: temperatureC,
            targetHundredthsGram: targetHundredthsGram,
            controlMode: .pressure,
            stages: [
                .init(target: 30, waterTenthsMl: stage1WaterTenths),
                .init(target: 90, waterTenthsMl: stage2WaterTenths),
            ],
            totalWaterLimitMl: totalWaterLimitMl,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 3,
                firstDurationSeconds: 5,
                compensationHundredthsGram: compensationHundredthsGram,
                inactiveStages: [
                    .init(target: 0, waterTenthsMl: 0),
                    .init(target: 0, waterTenthsMl: 0),
                ]
            ),
            category: "中烘"
        )
    }

    private func makeExtractionFrame(
        slotOrPhase: Int,
        elapsedSeconds: Int,
        valveOpen: Bool = true,
        statusBits: Int? = nil,
        manualStageRaw: Int = 93
    ) -> ExtractionTelemetry {
        let bits = statusBits ?? (valveOpen ? 64 : 0)
        return ExtractionTelemetry(
            slotOrPhase: slotOrPhase,
            elapsedSeconds: elapsedSeconds,
            pressureTenthsBar: 90,
            totalWaterTenthsMl: elapsedSeconds * 20,
            brewTemperatureHundredthsC: 9300,
            flowTenthsMlPerSecond: 20,
            statusBits: bits,
            manualStageRaw: manualStageRaw,
            raw: ByteFrame([])
        )
    }

    // MARK: - 1. VolumetricRateCalculator (OLS slope, sliding window, negative clamp, tare reset)

    @Test("VolumetricRateCalculator computes exact OLS linear slope and evicts samples outside 1.5-2.0s window")
    func volumetricRateCalculatorOlsAndWindow() {
        var calc = VolumetricRateCalculator(windowMs: 1_800)
        #expect(calc.windowMs == 1_800)

        // Slow early ramp: 0.5 g/s (50 cg/s) from t=0..2000ms
        for step in 0...10 {
            let t = Int64(step) * 200
            calc.record(timestampMs: t, netHundredthsGram: step * 10)
        }
        #expect(abs(calc.rateHundredthsGramPerSecond() - 50.0) < 0.01)

        // Fast steady extraction: 2.5 g/s (250 cg/s) from t=2200..4200ms
        // After 2000ms of fast flow, all old samples from <=2400ms are evicted from the 1.8s window.
        var weight = 100
        for step in 1...10 {
            let t = 2_000 + Int64(step) * 200
            weight += 50 // +0.5g per 0.2s = 2.5 g/s
            calc.record(timestampMs: t, netHundredthsGram: weight)
        }
        #expect(abs(calc.rateHundredthsGramPerSecond() - 250.0) < 0.5)
        #expect(abs(calc.rateGramsPerSecond() - 2.5) < 0.01)

        // Window clamping stays inside [1500, 2000]ms
        #expect(VolumetricRateCalculator(windowMs: 500).windowMs == 1_500)
        #expect(VolumetricRateCalculator(windowMs: 5_000).windowMs == 2_000)
    }

    @Test("VolumetricRateCalculator clamps negative slope to 0 and clears completely on reset")
    func volumetricRateCalculatorNegativeSlopeAndReset() {
        var calc = VolumetricRateCalculator(windowMs: 1_600)
        // Decreasing weight (cup vibration or lift)
        calc.record(timestampMs: 1_000, netHundredthsGram: 2_000)
        calc.record(timestampMs: 1_200, netHundredthsGram: 1_900)
        calc.record(timestampMs: 1_400, netHundredthsGram: 1_700)
        calc.record(timestampMs: 1_600, netHundredthsGram: 1_500)
        #expect(calc.rateHundredthsGramPerSecond() == 0.0)

        // Build positive slope, then reset (simulating tare confirmation)
        calc.reset()
        #expect(calc.sampleCount == 0)
        calc.record(timestampMs: 2_000, netHundredthsGram: 0)
        calc.record(timestampMs: 2_200, netHundredthsGram: 40)
        calc.record(timestampMs: 2_400, netHundredthsGram: 80)
        #expect(abs(calc.rateHundredthsGramPerSecond() - 200.0) < 0.01)

        // Reset purges history completely
        calc.reset()
        #expect(calc.sampleCount == 0)
        #expect(calc.rateHundredthsGramPerSecond() == 0.0)
        // Only 2 samples after reset (< minSamples 3) -> rate stays 0
        calc.record(timestampMs: 3_000, netHundredthsGram: 0)
        calc.record(timestampMs: 3_300, netHundredthsGram: 100)
        #expect(calc.rateHundredthsGramPerSecond() == 0.0)
    }

    // MARK: - 2. PredictiveStopConfiguration & ExtractionPolicy

    @Test("ExtractionPolicy predictive stop fires early by rate*lagMs, caps lookahead at 6.0g, and keeps 7s & 1.5s guards")
    func extractionPolicyPredictiveStopAndGuards() throws {
        // Part A: Steady 2.0 g/s flow with 1000ms lag -> +2.0g (200 cg) lookahead -> triggers at 34.0g for 36.0g target
        let policy = ExtractionPolicy(maxSampleAgeMs: 1_500, minimumBrewMs: 7_000)
        try policy.begin(
            id: 1,
            targetHundredthsGram: 3_600,
            compensationHundredthsGram: 100,
            nowMs: 1_000,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 1_000)
        )
        try policy.confirmTare(id: 1, baselineHundredthsGram: 500, atMs: 1_100)

        // Feed steady 2.0 g/s (200 cg/s = 40 cg per 200ms) up to t=9000ms (elapsed=8s >= 7s)
        var triggerReason: StopReason?
        var triggeredNet: Int?
        var net = 0
        for step in 1...100 {
            let t = 1_100 + Int64(step) * 200
            net += 40
            let reason = policy.sample(
                id: 1,
                reading: WeightReading(hundredthsGram: 500 + net, receivedAtMs: t),
                nowMs: t
            )
            if let reason {
                triggerReason = reason
                triggeredNet = net
                break
            }
        }
        #expect(triggerReason == .targetWeight)
        // Expected trigger at 34.0g (3400 cg) because 3400 + 200 = 3600
        #expect(triggeredNet == 3_400)
        let snap = try #require(policy.lastStopTriggerSnapshot)
        #expect(snap.usedPredictiveMode == true)
        #expect(snap.netAtTriggerHundredthsGram == 3_400)
        #expect(snap.predictedAddedHundredthsGram == 200)
        #expect(abs(snap.rateHundredthsGramPerSecond - 200.0) < 1.0)
        policy.end(id: 1)

        // Part B: 6.0g (600 cg) hard cap prevents massive scale jitter/spike from premature stop
        let spikePolicy = ExtractionPolicy(maxSampleAgeMs: 1_500, minimumBrewMs: 7_000)
        try spikePolicy.begin(
            id: 2,
            targetHundredthsGram: 3_600,
            compensationHundredthsGram: 0,
            nowMs: 1_000,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 2_500)
        )
        try spikePolicy.confirmTare(id: 2, baselineHundredthsGram: 0, atMs: 1_100)
        // Advance past 7s minimum brew time at low weight, then simulate massive bump (10 g/s -> raw lookahead = 25g!)
        #expect(spikePolicy.sample(id: 2, reading: WeightReading(hundredthsGram: 2_000, receivedAtMs: 8_200), nowMs: 8_200) == nil)
        #expect(spikePolicy.sample(id: 2, reading: WeightReading(hundredthsGram: 2_200, receivedAtMs: 8_400), nowMs: 8_400) == nil)
        #expect(spikePolicy.sample(id: 2, reading: WeightReading(hundredthsGram: 2_600, receivedAtMs: 8_600), nowMs: 8_600) == nil)
        // At 29.0g (2900 cg) with slope ~15 g/s, uncapped would be 2900 + 3750 = 6650 >= 3600,
        // but 6.0g hard cap limits effective net to 2900 + 600 = 3500 < 3600 -> MUST NOT stop!
        #expect(spikePolicy.sample(id: 2, reading: WeightReading(hundredthsGram: 2_900, receivedAtMs: 8_800), nowMs: 8_800) == nil)
        // At 30.0g (3000 cg), 3000 + 600 (capped) == 3600 -> stops now with predicted == 600!
        #expect(spikePolicy.sample(id: 2, reading: WeightReading(hundredthsGram: 3_000, receivedAtMs: 9_000), nowMs: 9_000) == .targetWeight)
        #expect(spikePolicy.lastStopTriggerSnapshot?.predictedAddedHundredthsGram == 600)
        spikePolicy.end(id: 2)

        // Part C: 7000ms minimum brew guard STILL blocks predictive stop before 7s
        let earlyPolicy = ExtractionPolicy(maxSampleAgeMs: 1_500, minimumBrewMs: 7_000)
        try earlyPolicy.begin(
            id: 3,
            targetHundredthsGram: 2_000,
            compensationHundredthsGram: 0,
            nowMs: 1_000,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 1_000)
        )
        try earlyPolicy.confirmTare(id: 3, baselineHundredthsGram: 0, atMs: 1_100)
        #expect(earlyPolicy.sample(id: 3, reading: WeightReading(hundredthsGram: 1_500, receivedAtMs: 5_000), nowMs: 5_000) == nil)
        #expect(earlyPolicy.sample(id: 3, reading: WeightReading(hundredthsGram: 2_100, receivedAtMs: 6_000), nowMs: 6_000) == nil)
        #expect(earlyPolicy.sample(id: 3, reading: WeightReading(hundredthsGram: 2_500, receivedAtMs: 7_900), nowMs: 7_900) == nil)
        // At t=8000ms (elapsed = 7000ms), now allowed to trigger
        #expect(earlyPolicy.sample(id: 3, reading: WeightReading(hundredthsGram: 2_600, receivedAtMs: 8_000), nowMs: 8_000) == .targetWeight)
        earlyPolicy.end(id: 3)

        // Part D: 1500ms stale scale checkHealth STILL triggers .scaleUnavailable in predictive mode
        let stalePolicy = ExtractionPolicy(maxSampleAgeMs: 1_500, minimumBrewMs: 7_000)
        try stalePolicy.begin(
            id: 4,
            targetHundredthsGram: 3_600,
            compensationHundredthsGram: 0,
            nowMs: 1_000,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 800)
        )
        try stalePolicy.confirmTare(id: 4, baselineHundredthsGram: 0, atMs: 1_200)
        #expect(stalePolicy.sample(id: 4, reading: WeightReading(hundredthsGram: 200, receivedAtMs: 2_000), nowMs: 2_000) == nil)
        #expect(stalePolicy.checkHealth(id: 4, nowMs: 3_400) == nil)
        #expect(stalePolicy.checkHealth(id: 4, nowMs: 3_501) == .scaleUnavailable)
        stalePolicy.end(id: 4)
    }

    @Test("ExtractionPolicy static mode remains 100% backward compatible when predictiveStop is disabled")
    func extractionPolicyBackwardCompatibleStaticMode() throws {
        let policy = ExtractionPolicy()
        try policy.begin(id: 10, targetHundredthsGram: 3_600, compensationHundredthsGram: 150, nowMs: 0)
        try policy.confirmTare(id: 10, baselineHundredthsGram: 100, atMs: 500)
        // Even with high slope, static mode uses exact +150 cg compensation
        #expect(policy.sample(id: 10, reading: WeightReading(hundredthsGram: 3_000, receivedAtMs: 7_000), nowMs: 7_000) == nil)
        #expect(policy.sample(id: 10, reading: WeightReading(hundredthsGram: 3_300, receivedAtMs: 7_200), nowMs: 7_200) == nil)
        #expect(policy.sample(id: 10, reading: WeightReading(hundredthsGram: 3_549, receivedAtMs: 7_400), nowMs: 7_400) == nil) // net=3449 + 150 = 3599
        #expect(policy.sample(id: 10, reading: WeightReading(hundredthsGram: 3_550, receivedAtMs: 7_600), nowMs: 7_600) == .targetWeight) // net=3450 + 150 = 3600
        #expect(policy.lastStopTriggerSnapshot?.usedPredictiveMode == false)
        policy.end(id: 10)
    }

    // MARK: - 3. Right-Lever Auto (slot 9) Predictive Stop vs Left-Lever (slot 6/7) Never Stops

    @Test("RightLeverAutoController (slot 9) supports predictive stop while left lever (slot 6/7) never triggers stop")
    func rightLeverPredictiveAndLeftLeverNeverStops() throws {
        let expectation = try RightLeverAutoController.SnapshotExpectation(
            targetHundredthsGram: 3_600,
            compensationHundredthsGram: 0,
            pressureLogic: false,
            variableFlowLogic: false,
            temperatureC: 93
        )

        // Right-lever slot 9 with predictive stop (lag 1000ms)
        let rightCtrl = RightLeverAutoController(minimumBrewMs: 7_000)
        try rightCtrl.begin(
            id: "right-1",
            startedAtMs: 1_000,
            expectation: expectation,
            predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 1_000)
        )
        #expect(rightCtrl.observeMachineFrame(makeExtractionFrame(slotOrPhase: 9, elapsedSeconds: 1), atMs: 2_000) == nil)
        // Lock software baseline at t=2000ms (resets rate calculator)
        rightCtrl.onSoftwareBaselineLocked(baselineHundredthsGram: 200, atMs: 2_000)

        var stoppedAtNet: Int?
        var net = 0
        for step in 1...100 {
            let t = 2_000 + Int64(step) * 200
            net += 40 // 2.0 g/s -> +2.0g predicted lookahead
            let action = rightCtrl.evaluate(
                nowMs: t,
                scaleReady: true,
                scaleSupportsTargetWeight: true,
                scaleCanTare: false,
                reading: WeightReading(hundredthsGram: 200 + net, receivedAtMs: t)
            )
            if action == .stopTargetWeight {
                stoppedAtNet = net
                break
            }
        }
        #expect(stoppedAtNet == 3_400)
        #expect(rightCtrl.lastStopTriggerSnapshot?.usedPredictiveMode == true)
        #expect(rightCtrl.lastStopTriggerSnapshot?.predictedAddedHundredthsGram == 200)

        // Left-lever slot 6 & slot 7 MUST disarm/reset and NEVER trigger stop
        for leftSlot in [6, 7] {
            let leftCtrl = RightLeverAutoController(minimumBrewMs: 7_000)
            try leftCtrl.begin(
                id: "left-\(leftSlot)",
                startedAtMs: 1_000,
                expectation: expectation,
                predictiveStop: PredictiveStopConfiguration(enabled: true, effectiveLagMs: 1_000)
            )
            leftCtrl.onSoftwareBaselineLocked(baselineHundredthsGram: 0, atMs: 2_000)
            // Observe physical left-lever frame
            _ = leftCtrl.observeMachineFrame(makeExtractionFrame(slotOrPhase: leftSlot, elapsedSeconds: 8), atMs: 9_000)
            #expect(leftCtrl.active == false)
            #expect(leftCtrl.weightStopArmed == false)
            let action = leftCtrl.evaluate(
                nowMs: 9_200,
                scaleReady: true,
                scaleSupportsTargetWeight: true,
                scaleCanTare: false,
                reading: WeightReading(hundredthsGram: 5_000, receivedAtMs: 9_200)
            )
            #expect(action == .none)
            #expect(leftCtrl.autoStopIssued == false)
        }
    }

    // MARK: - 4. OneShotBrewOverride (Factory lossless override, water relaxation, ratio, fw114 cap, custom writeback)

    @Test("OneShotBrewOverride overrides factory curve losslessly and safely relaxes maximumWaterMl & last stage quota")
    func oneShotOverrideFactoryLosslessAndWaterRelaxation() throws {
        let originalFactory = makeFactoryCurve(temperatureC: 93, flowMl: 60, weightTenthsGram: 360)
        let snapshotCopy = originalFactory
        let baseProfile = try FactoryCurveAdapter.profile(originalFactory, scaleConnected: true, slot: 1)

        // 18.0 g dose × 1:3.0 ratio = 54.0 g target; puck absorbs ~36 mL -> needs >= 54 + 36 + 15 = 105 mL
        // Original assigned water is 60 mL (15 + 45) -> last stage MUST expand cleanly!
        let override = OneShotBrewOverride(
            curveId: originalFactory.id,
            temperatureC: 95,
            yieldMode: .ratio(doseGrams: 18.0, ratio: 3.0)
        )
        let applied = try #require(override.apply(to: baseProfile, scaleConnected: true, firmwareInteger: CoffeeFirmwareProfiles.fw116, studioMode: true))

        // Original FactoryCurve value is completely untouched
        #expect(originalFactory == snapshotCopy)
        #expect(applied.profile.temperatureC == 95)
        #expect(applied.profile.targetHundredthsGram == 5_400)
        #expect(applied.profile.parameters.slot == 7)
        #expect(applied.result.waterLimitRelaxed == true)
        #expect(applied.result.estimatedAbsorptionMl == 36)
        #expect(applied.result.adjustedLastStageWaterTenthsMl > applied.result.originalLastStageWaterTenthsMl)
        #expect(applied.result.adjustedLastStageWaterTenthsMl % 10 == 0)
        let assignedMl = (applied.profile.parameters.firstFlowTenths + applied.profile.parameters.secondFlowTenths) / 10
        #expect(assignedMl >= 54 + 36 + 15)
        #expect(applied.profile.parameters.maximumWaterMl >= assignedMl)
        #expect(CustomCurveStartPolicy.permits(applied.profile.parameters))
        #expect(!applied.result.notices.isEmpty)
        #expect(applied.result.preheatCapWarning == nil)

        // Also verify low initial maximumWaterMl is directly expanded
        var tightParams = baseProfile.parameters
        tightParams.maximumWaterMl = 60
        let tightResult = try #require(override.apply(
            to: tightParams,
            baseTargetHundredthsGram: 3_600,
            scaleConnected: true
        ))
        #expect(tightResult.waterLimitRelaxed == true)
        #expect(tightResult.originalMaximumWaterMl == 60)
        #expect(tightResult.adjustedMaximumWaterMl >= 105)
        #expect(CustomCurveStartPolicy.permits(tightResult.parameters))
    }

    @Test("OneShotBrewOverride handles disabledManualStop, fw114 96C preheat cap, and custom template writeback")
    func oneShotOverrideModesFw114AndWriteback() throws {
        let custom = makeCustomCurve(temperatureC: 92, targetHundredthsGram: 3_600, totalWaterLimitMl: 60)
        let baseProfile = try #require(CustomCurveAdapter.profile(custom, scaleConnected: true, slot: 7))

        // Disabled BBW mode sets target to 0 and does not inflate water
        let bbwOff = OneShotBrewOverride(
            curveId: custom.id,
            temperatureC: 94,
            yieldMode: .disabledManualStop
        )
        let offApplied = try #require(bbwOff.apply(to: baseProfile, scaleConnected: true))
        #expect(offApplied.profile.targetHundredthsGram == 0)
        #expect(offApplied.profile.compensationHundredthsGram == 0)
        #expect(offApplied.result.waterLimitRelaxed == false)
        #expect(offApplied.profile.temperatureC == 94)

        // Firmware 1.1.4 Studio 0x11 preheat cap warning above 96C
        let hotOverride = OneShotBrewOverride(curveId: custom.id, temperatureC: 98)
        let fw114Result = try #require(hotOverride.apply(
            to: baseProfile.parameters,
            baseTargetHundredthsGram: 3_600,
            firmwareInteger: CoffeeFirmwareProfiles.fw114,
            studioMode: true
        ))
        #expect(fw114Result.preheatCapWarning != nil)
        #expect(OneShotBrewOverride.studioPreheatCeilingC(firmwareInteger: CoffeeFirmwareProfiles.fw114) == 96)
        #expect(OneShotBrewOverride.studioPreheatCeilingC(firmwareInteger: CoffeeFirmwareProfiles.fw116) == 105)

        // No warning at 96C on fw 1.1.4
        #expect(OneShotBrewOverride.preheatCapWarning(
            requestedTemperatureC: 96,
            studioMode: true,
            firmwareInteger: CoffeeFirmwareProfiles.fw114
        ) == nil)

        // Invalid out-of-range temperatures rejected
        let invalidTemp = OneShotBrewOverride(curveId: custom.id, temperatureC: 106)
        #expect(invalidTemp.apply(to: baseProfile.parameters, baseTargetHundredthsGram: 3_600) == nil)

        // Custom curve explicit template writeback produces valid CustomCurveDocument
        let ratioOverride = OneShotBrewOverride(
            curveId: custom.id,
            temperatureC: 94,
            yieldMode: .ratio(doseGrams: 18.0, ratio: 2.5) // 45.0g
        )
        let writeback = try #require(ratioOverride.applyingWriteback(to: custom))
        #expect(writeback.document.temperatureC == 94)
        #expect(writeback.document.targetHundredthsGram == 4_500)
        #expect(writeback.result.waterLimitRelaxed == true)
        try writeback.document.validate()
        #expect(CustomCurveAdapter.profile(writeback.document, scaleConnected: true, slot: 7) != nil)
    }

    // MARK: - 5. PostStopDripObserver (Read-only, non-blocking 3.5s window & outlier rejection)

    @Test("PostStopDripObserver settles steady drip after 3.5s and rejects cup removal or abnormal spikes")
    func postStopDripObserverSettlementAndRejection() throws {
        let trigger = PredictiveStopTriggerSnapshot(
            triggeredAtMs: 25_000,
            targetHundredthsGram: 3_600,
            netAtTriggerHundredthsGram: 3_450,
            rateHundredthsGramPerSecond: 200.0, // 2.0 g/s
            predictedAddedHundredthsGram: 150,
            effectiveLagMs: 750,
            usedPredictiveMode: true
        )

        // Normal 3.5s drip settling at 37.0g (+2.5g drip, +1.0g overshoot -> impliedLag = 1250ms)
        let observer = PostStopDripObserver()
        observer.begin(
            curveId: "factory-v3-001",
            trigger: trigger,
            baselineHundredthsGram: 100,
            scaleEpoch: 2,
            stopSettledAtMs: 25_200
        )
        #expect(observer.isObserving == true)
        #expect(observer.observeWeight(rawHundredthsGram: 3_650, receivedAtMs: 26_000, scaleEpoch: 2, scaleReady: true) == .observing(curveId: "factory-v3-001", deadlineMs: 28_700))
        #expect(observer.observeWeight(rawHundredthsGram: 3_780, receivedAtMs: 27_500, scaleEpoch: 2, scaleReady: true) == .observing(curveId: "factory-v3-001", deadlineMs: 28_700))
        #expect(observer.observeWeight(rawHundredthsGram: 3_800, receivedAtMs: 28_400, scaleEpoch: 2, scaleReady: true) == .observing(curveId: "factory-v3-001", deadlineMs: 28_700))
        let finalStatus = observer.observeWeight(rawHundredthsGram: 3_800, receivedAtMs: 28_700, scaleEpoch: 2, scaleReady: true)
        guard case .completed(let obs) = finalStatus else {
            Issue.record("Expected completed drip observation, got \(finalStatus)")
            return
        }
        #expect(obs.curveId == "factory-v3-001")
        #expect(obs.settledNetHundredthsGram == 3_700)
        #expect(obs.actualDripHundredthsGram == 250)
        #expect(obs.overshootHundredthsGram == 100)
        #expect(obs.impliedLagMs == 1_250)
        #expect(observer.isObserving == false)

        // Cup removal negative jump -> immediate rejection
        let cupRemovedObserver = PostStopDripObserver()
        cupRemovedObserver.begin(
            curveId: "factory-v3-001",
            trigger: trigger,
            baselineHundredthsGram: 100,
            scaleEpoch: 2,
            stopSettledAtMs: 25_200
        )
        _ = cupRemovedObserver.observeWeight(rawHundredthsGram: 3_650, receivedAtMs: 26_000, scaleEpoch: 2, scaleReady: true)
        let dropStatus = cupRemovedObserver.observeWeight(rawHundredthsGram: 100, receivedAtMs: 26_500, scaleEpoch: 2, scaleReady: true)
        #expect(dropStatus == .rejected(.cupRemovedOrNegativeJump))
        #expect(cupRemovedObserver.isObserving == false)

        // Abnormal huge spike (>15.0g added after stop) -> immediate rejection
        let spikeObserver = PostStopDripObserver()
        spikeObserver.begin(
            curveId: "factory-v3-001",
            trigger: trigger,
            baselineHundredthsGram: 100,
            scaleEpoch: 2,
            stopSettledAtMs: 25_200
        )
        let spikeStatus = spikeObserver.observeWeight(rawHundredthsGram: 5_200, receivedAtMs: 26_000, scaleEpoch: 2, scaleReady: true)
        #expect(spikeStatus == .rejected(.abnormalDripTooLarge))

        // Scale epoch change (tare/reconnect) -> immediate rejection
        let epochObserver = PostStopDripObserver()
        epochObserver.begin(
            curveId: "factory-v3-001",
            trigger: trigger,
            baselineHundredthsGram: 100,
            scaleEpoch: 2,
            stopSettledAtMs: 25_200
        )
        #expect(epochObserver.observeWeight(rawHundredthsGram: 3_600, receivedAtMs: 26_000, scaleEpoch: 3, scaleReady: true) == .rejected(.epochChanged))
        #expect(epochObserver.lastResolution?.observation == nil)
        #expect(epochObserver.lastResolution?.settledWeight == nil)
        #expect(spikeObserver.lastResolution?.observation == nil)
        #expect(spikeObserver.lastResolution?.settledWeight == nil)

        // Normal settle populates BOTH lag observation AND settledWeight (raw = net + baseline)
        let normalRes = try #require(observer.lastResolution)
        #expect(normalRes.observation?.settledRawHundredthsGram == 3_800)
        #expect(normalRes.settledWeight?.settledNetHundredthsGram == 3_700)
        #expect(normalRes.settledWeight?.settledRawHundredthsGram == 3_800)
        #expect(normalRes.settledWeight?.settledFromPeakBeforeCupRemoval == false)

        // Early cup lift after rising drip rejects lag learning BUT preserves pre-lift peak weight!
        let cupRes = try #require(cupRemovedObserver.lastResolution)
        #expect(cupRes.observation == nil)
        #expect(cupRes.rejectionReason == .cupRemovedOrNegativeJump)
        #expect(cupRes.settledWeight?.settledNetHundredthsGram == 3_550)
        #expect(cupRes.settledWeight?.settledRawHundredthsGram == 3_650)
        #expect(cupRes.settledWeight?.settledFromPeakBeforeCupRemoval == true)

        // Slow-flow ristretto (<0.3 g/s): rejects lag learning while still capturing 3.5s settled final weight!
        let slowTrigger = PredictiveStopTriggerSnapshot(
            triggeredAtMs: 30_000,
            targetHundredthsGram: 2_800,
            netAtTriggerHundredthsGram: 2_720,
            rateHundredthsGramPerSecond: 20.0, // 0.2 g/s < 0.3 g/s
            predictedAddedHundredthsGram: 80,
            effectiveLagMs: 750,
            usedPredictiveMode: true
        )
        let slowObs = PostStopDripObserver()
        slowObs.begin(curveId: "factory-v3-002", trigger: slowTrigger, baselineHundredthsGram: 50, scaleEpoch: 1, stopSettledAtMs: 30_200)
        #expect(slowObs.isObserving == true)
        _ = slowObs.observeWeight(rawHundredthsGram: 2_830, receivedAtMs: 32_500, scaleEpoch: 1, scaleReady: true)
        let slowStatus = slowObs.observeWeight(rawHundredthsGram: 2_850, receivedAtMs: 33_700, scaleEpoch: 1, scaleReady: true)
        #expect(slowStatus == .rejected(.insufficientFlowRate))
        #expect(slowObs.lastResolution?.observation == nil)
        #expect(slowObs.lastResolution?.settledWeight?.settledNetHundredthsGram == 2_800)
        #expect(slowObs.lastResolution?.settledWeight?.settledRawHundredthsGram == 2_850)

        // Non-target-weight scale stop (settled-weight-only mode): never emits lag observation, emits settled weight!
        let manualObs = PostStopDripObserver()
        manualObs.beginSettledWeightOnly(
            curveId: "factory-v3-003",
            netAtStopHundredthsGram: 3_400,
            baselineHundredthsGram: 0,
            scaleEpoch: 4,
            stopSettledAtMs: 40_000
        )
        #expect(manualObs.isObserving == true)
        _ = manualObs.observeWeight(rawHundredthsGram: 3_520, receivedAtMs: 42_500, scaleEpoch: 4, scaleReady: true)
        _ = manualObs.observeWeight(rawHundredthsGram: 3_540, receivedAtMs: 43_500, scaleEpoch: 4, scaleReady: true)
        #expect(manualObs.lastResolution?.observation == nil)
        #expect(manualObs.lastResolution?.settledWeight?.settledNetHundredthsGram == 3_540)
        #expect(manualObs.lastResolution?.settledWeight?.settledRawHundredthsGram == 3_540)
    }
}
