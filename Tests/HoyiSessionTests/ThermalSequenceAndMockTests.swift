import Foundation
import HoyiProtocol
import Testing
@testable import HoyiSession

private final class DeterministicClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowMs: Int64

    init(initialMs: Int64 = 1_000) {
        self.nowMs = initialMs
    }

    func get() -> Int64 {
        lock.withLock { nowMs }
    }

    func set(_ value: Int64) {
        lock.withLock { nowMs = value }
    }

    func advance(by deltaMs: Int64) -> Int64 {
        lock.withLock {
            nowMs += deltaMs
            return nowMs
        }
    }
}

private final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ newValue: T) {
        lock.withLock { value = newValue }
    }

    func mutate(_ transform: (inout T) -> Void) {
        lock.withLock { transform(&value) }
    }
}

private func makeAutoPourSequence(
    pours: Int = 3,
    waterPerPourMl: Int = 40,
    flowTenths: Int = 40,
    cycleEverySeconds: Int = 25,
    startTemperatureC: Int = 96,
    laterTemperatureC: Int? = 90,
    changeAtPour: Int = 2,
    targetHundredthsGram: Int = 11_000
) -> CurveSequenceDocument {
    CurveSequenceDocument(
        id: "seq-preset-test-auto-pour",
        name: "Test Auto Pour",
        targetHundredthsGram: targetHundredthsGram,
        mode: .autoPour,
        autoPour: CurveSequenceDocument.AutoPourConfig(
            pours: pours,
            waterPerPourMl: waterPerPourMl,
            firstPourMl: nil,
            flowTenthsMlPerSecond: flowTenths,
            cycleEverySeconds: cycleEverySeconds,
            firstCycleSeconds: nil,
            startTemperatureC: startTemperatureC,
            laterTemperatureC: laterTemperatureC,
            changeAtPour: changeAtPour,
            doseTenthsGram: 150
        )
    )
}

private func approxEqual(_ lhs: Double, _ rhs: Double, tolerance: Double = 1e-9) -> Bool {
    abs(lhs - rhs) <= tolerance
}

@Suite("ThermalSequenceAndMockTests")
struct ThermalSequenceAndMockTests {

    @Test
    func firmwarePiModelMatchesPiecewiseRegimes() {
        #expect(FirmwareHeaterPiModel.piPeriodSec == 0.6)

        // Sub-0.6s ticks hold lastDuty (default 0.05) until 0.6s elapses.
        let subTick = FirmwareHeaterPiModel()
        #expect(approxEqual(subTick.step(dtSec: 0.2, setpointC: 93.0, tempC: 80.0, isBrewing: false, flowMlPerSec: 0.0), 0.05))
        #expect(approxEqual(subTick.step(dtSec: 0.2, setpointC: 93.0, tempC: 80.0, isBrewing: false, flowMlPerSec: 0.0), 0.05))
        #expect(approxEqual(subTick.step(dtSec: 0.2, setpointC: 93.0, tempC: 80.0, isBrewing: false, flowMlPerSec: 0.0), 1.0))

        // Idle Band 1: e <= -0.1 resets integral to 0 and outputs 0%.
        // Use exact binary -0.1 boundary (0.0 - 0.1 == -0.1) because 93.0 - 93.1 is -0.09999999999999432 in IEEE 754.
        let idleNegBoundary = FirmwareHeaterPiModel(integralAccum: 250.0, accumSec: 0.0, lastDuty: 0.5)
        #expect(approxEqual(idleNegBoundary.step(dtSec: 0.6, setpointC: 0.0, tempC: 0.1, isBrewing: false, flowMlPerSec: 0.0), 0.0))
        #expect(approxEqual(idleNegBoundary.currentIntegral, 0.0))
        let idleNeg = FirmwareHeaterPiModel(integralAccum: 250.0, accumSec: 0.0, lastDuty: 0.5)
        #expect(approxEqual(idleNeg.step(dtSec: 0.6, setpointC: 93.0, tempC: 93.2, isBrewing: false, flowMlPerSec: 0.0), 0.0))
        #expect(approxEqual(idleNeg.currentIntegral, 0.0))
        #expect(approxEqual(idleNeg.step(dtSec: 0.6, setpointC: 93.0, tempC: 94.0, isBrewing: false, flowMlPerSec: 0.0), 0.0))

        // Idle Band 2: -0.1 < e < 1.0 (Kp = 23, Ki = 0.5, I_limit = 3%).
        let idleBand2 = FirmwareHeaterPiModel()
        let b2Duty = idleBand2.step(dtSec: 0.6, setpointC: 93.0, tempC: 92.5, isBrewing: false, flowMlPerSec: 0.0)
        // e = 0.5 -> p = 11.5, i = 0.25 -> (11.5 + 0.0025) / 100 = 0.115025
        #expect(approxEqual(b2Duty, 0.115025))
        let idleBand2Sat = FirmwareHeaterPiModel(integralAccum: 299.9)
        _ = idleBand2Sat.step(dtSec: 0.6, setpointC: 93.0, tempC: 92.5, isBrewing: false, flowMlPerSec: 0.0)
        #expect(approxEqual(idleBand2Sat.currentIntegral, 300.0))

        // Idle Band 3: 1.0 <= e < 1.5 (Kp = 10, Ki = 2.0, I_limit = 15%).
        let idleBand3 = FirmwareHeaterPiModel()
        let b3Duty = idleBand3.step(dtSec: 0.6, setpointC: 93.0, tempC: 91.8, isBrewing: false, flowMlPerSec: 0.0)
        // e = 1.2 -> p = 12.0, i = 2.4 -> (12.0 + 0.024) / 100 = 0.12024
        #expect(approxEqual(b3Duty, 0.12024))

        // Idle Band 4: 1.5 <= e < 10.0 (Kp = 5, Ki = 2.0, I_limit = 10%).
        let idleBand4 = FirmwareHeaterPiModel()
        let b4Duty = idleBand4.step(dtSec: 0.6, setpointC: 93.0, tempC: 88.0, isBrewing: false, flowMlPerSec: 0.0)
        // e = 5.0 -> p = 25.0, i = 10.0 -> (25.0 + 0.10) / 100 = 0.251
        #expect(approxEqual(b4Duty, 0.251))

        // Idle Band 5: e >= 10.0 direct 100% bang-bang (bypasses PI without resetting integral).
        let idleBand5 = FirmwareHeaterPiModel(integralAccum: 42.0)
        let b5Duty = idleBand5.step(dtSec: 0.6, setpointC: 93.0, tempC: 83.0, isBrewing: false, flowMlPerSec: 0.0)
        #expect(approxEqual(b5Duty, 1.0))
        #expect(approxEqual(idleBand5.currentIntegral, 42.0))

        // Brewing PI: Kp = 20, Ki = 100, I_limit = 15%; no override at flow == 2.5.
        let brewNormal = FirmwareHeaterPiModel()
        let brewDuty = brewNormal.step(dtSec: 0.6, setpointC: 93.0, tempC: 92.5, isBrewing: true, flowMlPerSec: 2.5)
        // e = 0.5 -> p = 10.0, i = 50.0 -> (10.0 + 0.5) / 100 = 0.105
        #expect(approxEqual(brewDuty, 0.105))

        // Brewing high-flow override: flow > 2.5 && T < T_set -> 100%.
        let brewOverride = brewNormal.copy()
        #expect(approxEqual(brewOverride.step(dtSec: 0.6, setpointC: 93.0, tempC: 92.9, isBrewing: true, flowMlPerSec: 2.51), 1.0))
        // High flow at or above setpoint does NOT force 100% (retains accumulated integral: 60 / 10000 = 0.006).
        #expect(approxEqual(brewOverride.step(dtSec: 0.6, setpointC: 93.0, tempC: 93.0, isBrewing: true, flowMlPerSec: 4.5), 0.006))
        // copy() kept brewNormal untouched.
        #expect(approxEqual(brewNormal.currentDuty, 0.105))
    }

    @Test
    func greyBoxObserverTracksHeatAndFlowDelay() {
        #expect(GreyBoxThermalObserver.stepSec == 0.2)
        #expect(GreyBoxThermalObserver.uDelaySteps == 25)
        #expect(GreyBoxThermalObserver.fDelaySteps == 22)
        #expect(approxEqual(GreyBoxThermalObserver.kHeat, 1.24083))
        #expect(approxEqual(GreyBoxThermalObserver.kFlow, 0.00349))
        #expect(approxEqual(GreyBoxThermalObserver.k12, 0.04380))
        #expect(approxEqual(GreyBoxThermalObserver.k21, 0.07593))
        #expect(approxEqual(GreyBoxThermalObserver.kF2, 0.00076))
        #expect(approxEqual(GreyBoxThermalObserver.kAmb, 0.00060))
        #expect(approxEqual(GreyBoxThermalObserver.tIn, 22.0))
        #expect(approxEqual(GreyBoxThermalObserver.tAmb, 25.0))
        #expect(approxEqual(GreyBoxThermalObserver.qCore, 0.08))
        #expect(approxEqual(GreyBoxThermalObserver.qNtc, 0.002))
        #expect(approxEqual(GreyBoxThermalObserver.rMeas, 0.09))
        #expect(ThermalCommandGovernor.maxPreheatC == 96)
        #expect(ThermalCommandGovernor.prePourRestoreWindowMs == 1_200)

        // Heat transport delay: PI fires at k=2 (600 ms); 26-slot FIFO (uDelaySteps + 1) releases it at k=28.
        let heatBase = GreyBoxThermalObserver()
        let heatStep = GreyBoxThermalObserver()
        heatBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 0)
        heatStep.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 0)
        for k in 0..<28 {
            let t = Int64(k + 1) * 200
            heatBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: t)
            heatStep.observe(tempC: 93.0, activeSetpointC: 105.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: t)
            #expect(approxEqual(heatStep.estimatedCoreC, heatBase.estimatedCoreC, tolerance: 1e-12))
            #expect(approxEqual(heatStep.estimatedNtcC, heatBase.estimatedNtcC, tolerance: 1e-12))
        }
        heatBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 29 * 200)
        heatStep.observe(tempC: 93.0, activeSetpointC: 105.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 29 * 200)
        #expect(heatStep.estimatedCoreC > heatBase.estimatedCoreC + 0.05)

        // Flow transport delay: flow injected at k=0 (200 ms); 23-slot FIFO (fDelaySteps + 1) releases it at k=23.
        let flowBase = GreyBoxThermalObserver()
        let flowStep = GreyBoxThermalObserver()
        flowBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 0)
        flowStep.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 0)
        for k in 0..<23 {
            let t = Int64(k + 1) * 200
            flowBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: t)
            flowStep.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 8.0, nowMs: t)
            #expect(approxEqual(flowStep.estimatedCoreC, flowBase.estimatedCoreC, tolerance: 1e-12))
            #expect(approxEqual(flowStep.estimatedNtcC, flowBase.estimatedNtcC, tolerance: 1e-12))
        }
        flowBase.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: 24 * 200)
        flowStep.observe(tempC: 93.0, activeSetpointC: 93.0, isBrewing: false, flowMlPerSec: 8.0, nowMs: 24 * 200)
        #expect(flowStep.estimatedCoreC < flowBase.estimatedCoreC - 0.1)

        // Long rollout with extreme flow remains finite and bounded.
        for k in 25..<200 {
            flowStep.observe(tempC: 88.0, activeSetpointC: 96.0, isBrewing: true, flowMlPerSec: 25.0, nowMs: Int64(k) * 200)
            #expect(flowStep.estimatedCoreC.isFinite)
            #expect(flowStep.estimatedNtcC.isFinite)
        }

        // Governor clamps predictive boost <= 96°C.
        let coldObserver = GreyBoxThermalObserver()
        for k in 0..<10 {
            coldObserver.observe(tempC: 86.0, activeSetpointC: 95.0, isBrewing: false, flowMlPerSec: 0.0, nowMs: Int64(k) * 200)
        }
        let boosted = ThermalCommandGovernor.chooseRestSetpoint(
            observer: coldObserver,
            measuredTempC: 86.0,
            targetC: 95,
            remainingToDueMs: 15_000
        )
        #expect(boosted <= 96)
        #expect(boosted >= 95)

        // Governor applies 0%-PWM active braking when stored core heat coasts above target.
        let hotObserver = GreyBoxThermalObserver()
        hotObserver.observe(tempC: 93.0, activeSetpointC: 96.0, isBrewing: true, flowMlPerSec: 0.0, nowMs: 0)
        for k in 1...40 {
            hotObserver.observe(tempC: 93.0, activeSetpointC: 96.0, isBrewing: true, flowMlPerSec: 0.0, nowMs: Int64(k) * 200)
        }
        let braked = ThermalCommandGovernor.chooseRestSetpoint(
            observer: hotObserver,
            measuredTempC: 93.1,
            targetC: 93,
            remainingToDueMs: 10_000
        )
        #expect(braked == 91)
    }

    @Test
    func sequenceControllerSingleTimelineAndUnknownAbort() async throws {
        #expect(SequenceExecutionController.restWaitTimeoutMs == 90_000)

        let doc = makeAutoPourSequence()
        try doc.validate()
        let runs = doc.buildRuns()
        #expect(runs.count == 3)
        #expect(doc.totalPlannedWaterMl == 120)

        let empty = ByteFrame([])
        let ctrl = try SequenceExecutionController(
            document: doc,
            runs: runs,
            shotId: "shot-seq-1",
            scaleMode: true,
            totalTargetHundredthsGram: 11_000,
            startedAtMs: 1_000
        )

        // Pre-tare is allowed only before pour 1 (run index 0).
        #expect(await ctrl.shouldPreTareBeforeRun(0))
        #expect(!(await ctrl.suppressAutomaticTareForRun(0)))
        #expect(!(await ctrl.shouldPreTareBeforeRun(1)))
        #expect(await ctrl.suppressAutomaticTareForRun(1))
        #expect(!(await ctrl.shouldPreTareBeforeRun(2)))
        #expect(await ctrl.suppressAutomaticTareForRun(2))

        // Pour 1 projects onto unified single-cup timeline.
        let f1 = await ctrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9600, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 11_000
        )
        #expect(f1.totalWaterTenthsMl == 400)
        #expect(f1.elapsedSeconds == 10)

        await ctrl.onUnderlyingState(.endedObserved, nowMs: 11_000)
        #expect(await ctrl.phase == .resting)
        #expect(await ctrl.effectiveExtractionState == .running)

        let restFrame = await ctrl.projectRestFrame(
            IdleTelemetry(
                brewTemperatureHundredthsC: 9400, steamTemperatureHundredthsC: 12000,
                brewPressureTenthsBar: 0, steamPressureTenthsBar: 8, sleepStateRaw: 0,
                alarmBits: 0, cupCount: 10, extraSensorRaw: 0, raw: empty
            ),
            nowMs: 15_000
        )
        #expect(restFrame?.totalWaterTenthsMl == 400)
        #expect(restFrame?.flowTenthsMlPerSecond == 0)
        #expect(restFrame?.statusBits == 64)
        #expect(restFrame?.elapsedSeconds == 14)

        // At 26_000ms (1_000 + 25_000), cooling from 96 -> 90 dispatches pour 2 aligned to 93°C.
        let dispatch2 = await ctrl.evaluateRestTick(
            nowMs: 26_000,
            coffeeReady: true,
            studioMode: true,
            correctedHundredthsC: 9300
        )
        guard case .dispatchNextRun(let nextRun, let aligned, _) = dispatch2 else {
            Issue.record("Expected dispatchNextRun for pour 2, got \(dispatch2)")
            return
        }
        #expect(nextRun.index == 1)
        #expect(aligned.temperatureC == 93)
        #expect(await ctrl.markNextRunDispatched(runIndex: 1, nowMs: 26_000))

        // Pour 2 adds cumulative water (400 + 300 = 700 tenths).
        let f2 = await ctrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 7, pressureTenthsBar: 3, totalWaterTenthsMl: 300,
                brewTemperatureHundredthsC: 9250, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 33_000
        )
        #expect(f2.totalWaterTenthsMl == 700)
        #expect(f2.elapsedSeconds == 32)

        // Injecting OUTCOME_UNKNOWN on pour 2 immediately halts pour 3.
        await ctrl.onUnderlyingState(.outcomeUnknown, nowMs: 34_000)
        #expect(await ctrl.phase == .outcomeUnknown)
        #expect(await ctrl.effectiveExtractionState == .outcomeUnknown)
        #expect(!(await ctrl.active))
        #expect(!(await ctrl.markNextRunDispatched(runIndex: 2, nowMs: 52_000)))
        #expect(await ctrl.evaluateRestTick(nowMs: 52_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9000) == .keepWaiting)

        // Disconnect during rest after pour 2 also immediately halts pour 3.
        let disconnectCtrl = try SequenceExecutionController(
            document: doc,
            runs: runs,
            shotId: "shot-seq-disconnect",
            scaleMode: true,
            totalTargetHundredthsGram: 11_000,
            startedAtMs: 0
        )
        _ = await disconnectCtrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9600, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 10_000
        )
        await disconnectCtrl.onUnderlyingState(.endedObserved, nowMs: 10_000)
        #expect(await disconnectCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9300) != .keepWaiting)
        #expect(await disconnectCtrl.markNextRunDispatched(runIndex: 1, nowMs: 25_000))
        await disconnectCtrl.onUnderlyingState(.endedObserved, nowMs: 35_000)
        let abort = await disconnectCtrl.evaluateRestTick(nowMs: 40_000, coffeeReady: false, studioMode: true, correctedHundredthsC: 9000)
        #expect(abort == .abortFailed(reason: SequenceExecutionController.reasonInterPourDisconnected))
        #expect(await disconnectCtrl.phase == .outcomeUnknown)
        #expect(!(await disconnectCtrl.markNextRunDispatched(runIndex: 2, nowMs: 60_000)))

        // 90s rest cap and [-2.0°C, +1.5°C] feedforward window on a reheat sequence.
        let reheatDoc = makeAutoPourSequence(startTemperatureC: 90, laterTemperatureC: 94, changeAtPour: 2)
        let reheatCtrl = try SequenceExecutionController(
            document: reheatDoc,
            runs: reheatDoc.buildRuns(),
            shotId: "shot-seq-reheat",
            scaleMode: false,
            totalTargetHundredthsGram: 0,
            startedAtMs: 0
        )
        _ = await reheatCtrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9000, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 10_000
        )
        await reheatCtrl.onUnderlyingState(.endedObserved, nowMs: 10_000)
        // Below -1.5°C with unaligned observer waits; at +1.5°C dispatches; past 90s aborts.
        #expect(await reheatCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9240) == .keepWaiting)
        #expect(await reheatCtrl.evaluateRestTick(nowMs: 115_001, coffeeReady: true, studioMode: true, correctedHundredthsC: 9240)
            == .abortFailed(reason: SequenceExecutionController.reasonInterPourTempTimeout))
        #expect(await reheatCtrl.phase == .endedObserved)

        // Lead-start window check: +1.5°C overshoot ceiling passes when observer is aligned; +1.6°C waits;
        // -2.0°C passes when observer predicts coast-up >= target - 0.5°C; -2.1°C waits.
        let windowCtrl = try SequenceExecutionController(
            document: reheatDoc,
            runs: reheatDoc.buildRuns(),
            shotId: "shot-seq-window",
            scaleMode: false,
            totalTargetHundredthsGram: 0,
            startedAtMs: 0
        )
        _ = await windowCtrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9000, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 10_000
        )
        await windowCtrl.onUnderlyingState(.endedObserved, nowMs: 10_000)
        await windowCtrl.observeRestTemperature(correctedHundredthsC: 9540, nowMs: 24_800, boilerSetpointC: 94)
        let tooHot = await windowCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9560)
        #expect(tooHot == .keepWaiting)
        let atCeiling = await windowCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9550)
        if case .dispatchNextRun(_, _, let allowLead) = atCeiling {
            #expect(allowLead)
        } else {
            Issue.record("Expected dispatch at +1.5°C overshoot ceiling, got \(atCeiling)")
        }

        let leadCtrl = try SequenceExecutionController(
            document: reheatDoc,
            runs: reheatDoc.buildRuns(),
            shotId: "shot-seq-lead",
            scaleMode: false,
            totalTargetHundredthsGram: 0,
            startedAtMs: 0
        )
        _ = await leadCtrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9000, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 10_000
        )
        await leadCtrl.onUnderlyingState(.endedObserved, nowMs: 10_000)
        // Drive core hot enough for a strong zero-heat coast-up peak while NTC is at 92.0°C (target 94°C).
        // Using 105°C active setpoint triggers idle bang-bang (100% duty) so core charges across the 5s transport delay.
        await leadCtrl.observeRestTemperature(correctedHundredthsC: 9200, nowMs: 12_000, boilerSetpointC: 105)
        for step in 1...60 {
            await leadCtrl.observeRestTemperature(correctedHundredthsC: 9200, nowMs: 12_000 + Int64(step) * 200, boilerSetpointC: 105)
        }
        #expect(await leadCtrl.predictedZeroHeatPeakHundredthsC(correctedHundredthsC: 9200) >= 9350)
        let belowLeadFloor = await leadCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9190)
        #expect(belowLeadFloor == .keepWaiting)
        let atLeadFloor = await leadCtrl.evaluateRestTick(nowMs: 25_000, coffeeReady: true, studioMode: true, correctedHundredthsC: 9200)
        if case .dispatchNextRun(_, _, let allowLead) = atLeadFloor {
            #expect(allowLead)
        } else {
            Issue.record("Expected lead-compensated dispatch at -2.0°C, got \(atLeadFloor)")
        }

        // Inter-pour 0x11 brewWait returning UNKNOWN immediately transitions sequence to OUTCOME_UNKNOWN and halts pour 3.
        let preheatUnknownCtrl = try SequenceExecutionController(
            document: reheatDoc,
            runs: reheatDoc.buildRuns(),
            shotId: "shot-seq-preheat-unknown",
            scaleMode: false,
            totalTargetHundredthsGram: 0,
            startedAtMs: 0
        )
        _ = await preheatUnknownCtrl.projectExtractionFrame(
            ExtractionTelemetry(
                slotOrPhase: 8, elapsedSeconds: 10, pressureTenthsBar: 3, totalWaterTenthsMl: 400,
                brewTemperatureHundredthsC: 9000, flowTenthsMlPerSecond: 40, statusBits: 65,
                manualStageRaw: 0, raw: empty
            ),
            nowMs: 10_000
        )
        await preheatUnknownCtrl.onUnderlyingState(.endedObserved, nowMs: 10_000)
        #expect(await preheatUnknownCtrl.markInterPourPreheatRequesting(runIndex: 1, targetC: 95, nowMs: 12_000))
        await preheatUnknownCtrl.markInterPourPreheatResult(runIndex: 1, targetC: 95, succeeded: false, unknown: true, nowMs: 12_500)
        #expect(await preheatUnknownCtrl.phase == .outcomeUnknown)
        #expect(await preheatUnknownCtrl.terminalReason == SequenceExecutionController.reasonInterPourPreheatUnknown)
        #expect(!(await preheatUnknownCtrl.markNextRunDispatched(runIndex: 1, nowMs: 25_000)))
    }

    @Test
    func mockRuntimeCompletesFullBrewAndFaultInjection() async throws {
        let clock = DeterministicClock(initialMs: 1_000)
        let runtime = MockDeviceRuntime(clock: { clock.get() })

        // 5-second linear preheat in Studio Mode driving BrewPreparation to READY.
        #expect(await runtime.beginPreheat(targetC: 99) == .notStudioMode)
        #expect(await runtime.changeSetting(.runMode(studio: true)) == nil)
        #expect(await runtime.beginPreheat(targetC: 99) == nil)
        #expect(await runtime.preheatActive)

        let prep = BrewPreparation()
        let token = try #require(prep.begin(profile: "factory-v3-001", target: 99))
        #expect(prep.written(token: token, result: .succeeded(), sampleSerial: 0))

        guard case .idle(let p0)? = await runtime.sample().coffee else {
            Issue.record("Expected IdleTelemetry at preheat start")
            return
        }
        #expect(p0.brewTemperatureHundredthsC == 9300)
        #expect(!prep.observe(sampleSerial: 1, correctedHundredthsC: p0.brewTemperatureHundredthsC))

        clock.set(3_500)
        guard case .idle(let pMid)? = await runtime.sample().coffee else {
            Issue.record("Expected IdleTelemetry at preheat midpoint")
            return
        }
        #expect(pMid.brewTemperatureHundredthsC == 9600)

        clock.set(6_000)
        guard case .idle(let pEnd)? = await runtime.sample().coffee else {
            Issue.record("Expected IdleTelemetry at preheat end")
            return
        }
        #expect(pEnd.brewTemperatureHundredthsC == 9900)
        #expect(prep.observe(sampleSerial: 2, correctedHundredthsC: pEnd.brewTemperatureHundredthsC))
        #expect(prep.matches(profile: "factory-v3-001", target: 99))
        #expect(await runtime.cancelPreheat() == nil)
        prep.consumed()

        // Scale battery/weight injection.
        await runtime.setScaleBatteryPercent(82)
        let batterySnap = await runtime.sample()
        #expect(batterySnap.scaleCapabilities?.battery == true)
        #expect(batterySnap.scaleCapabilities?.tare == true)
        #expect(batterySnap.scaleCapabilities?.eligibleForTargetWeight == true)
        #expect(batterySnap.scaleObservation?.batteryPercent == 82)
        await runtime.setScaleWeight(hundredthsGram: 4_560, flowHundredthsPerSec: 120)
        let injectedScale = await runtime.sample()
        #expect(injectedScale.scaleObservation?.hundredthsGram == 4_560)
        #expect(injectedScale.scaleObservation?.hundredthsGramPerSecond == 120)
        await runtime.resetScaleWeightOverride()

        // Single-curve 4-segment shot with bloom traverses all 5 phases (stage1 -> bloom -> stage2 -> stage3 -> stage4) -> ENDED_OBSERVED.
        let fivePhaseParams = StartParameters(
            pressureLogic: false,
            variableFlowLogic: true,
            segmentCount: 4,
            slot: 7,
            temperatureC: 93,
            maximumWaterMl: 20,
            firstSegmentFlowMode: true,
            preinfusionSeconds: 2,
            target1: 40,
            target2: 40,
            target3: 40,
            target4: 40,
            firstFlowTenths: 50,
            firstDurationSeconds: 0,
            secondFlowTenths: 50,
            thirdFlowTenths: 50,
            fourthFlowTenths: 50
        )
        #expect(CustomCurveStartPolicy.permits(fivePhaseParams))
        try await runtime.start(now: 10_000, slot: 7, parameters: fivePhaseParams)
        var t: Int64 = 10_000
        while await runtime.shotState == .running && t < 30_000 {
            t += 250
            _ = await runtime.sample(now: t)
        }
        #expect(await runtime.shotState == .endedObserved)
        #expect(await runtime.visitedSingleCurvePhases == [.stage1, .bloom, .stage2, .stage3, .stage4])

        // Fault injection on MockDeviceRuntime suppresses machine telemetry while disconnected.
        await runtime.setCoffeeState(.failed, failure: .connect)
        let failedSnap = await runtime.sample(now: t + 250)
        #expect(failedSnap.coffeeState == .failed)
        #expect(failedSnap.coffeeFailure == .connect)
        #expect(failedSnap.coffee == nil)

        // Deterministic OUTCOME_UNKNOWN recovery gate via MockExtractionScenario.
        let scenarioClock = DeterministicClock(initialMs: 1_000)
        let owner = MockScenarioOwner()
        let wrongOwner = MockScenarioOwner()
        let clockOwner = LockedBox<MockScenarioOwner?>(owner)
        let deliveredFrames = LockedBox<[HoyiMessage]>([])
        let deliveredStates = LockedBox<[DeviceState]>([])

        let nonMock = MockExtractionScenario(
            mockMode: false,
            clockOwned: { clockOwner.get() == $0 },
            hubAbsent: { true },
            clock: { scenarioClock.get() },
            deliverCoffeeFrame: { frame in deliveredFrames.mutate { $0.append(frame) } },
            deliverCoffeeState: { state in deliveredStates.mutate { $0.append(state) } }
        )
        do {
            try await nonMock.install(owner: owner)
            Issue.record("Expected non-mock scenario install to throw")
        } catch {
            // expected
        }

        let scenario = MockExtractionScenario(
            mockMode: true,
            clockOwned: { clockOwner.get() == $0 },
            hubAbsent: { true },
            clock: { scenarioClock.get() },
            deliverCoffeeFrame: { frame in deliveredFrames.mutate { $0.append(frame) } },
            deliverCoffeeState: { state in deliveredStates.mutate { $0.append(state) } }
        )
        try await scenario.install(owner: owner)

        let shotParams = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 1, slot: 7,
            temperatureC: 93, maximumWaterMl: 120, firstSegmentFlowMode: false,
            preinfusionSeconds: 0, target1: 0, target2: 0, target3: 0, target4: 0,
            firstFlowTenths: 100, firstDurationSeconds: 1, secondFlowTenths: 100,
            thirdFlowTenths: 100, fourthFlowTenths: 100
        )

        do {
            _ = try await scenario.start(owner: wrongOwner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0)
            Issue.record("Expected wrong owner start to throw")
        } catch {
            // expected
        }

        // Inject UNKNOWN on start completion -> deterministically enters OUTCOME_UNKNOWN recovery gate.
        #expect(try await scenario.start(owner: owner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0))
        #expect(try await scenario.state() == .starting)
        let startId = try #require(await scenario.pendingStartId())
        try await scenario.completeStart(owner: owner, requestId: startId, result: .unknown(reason: "injected drop"))
        #expect(try await scenario.state() == .outcomeUnknown)
        #expect(await scenario.displayOutcomeWasUnknown() == true)
        #expect(ShotSafetyPolicy.reason(shot: try await scenario.state(), coffee: .ready) == .outcomeUnknown)

        // Fresh run: disconnect while RUNNING -> OUTCOME_UNKNOWN without fabricating frames.
        try await scenario.clear(owner: owner)
        try await scenario.install(owner: owner)
        #expect(try await scenario.start(owner: owner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0))
        let runningStartId = try #require(await scenario.pendingStartId())
        try await scenario.completeStart(owner: owner, requestId: runningStartId, result: .succeeded())
        #expect(try await scenario.state() == .running)
        try await scenario.coffeeState(owner: owner, state: .disconnected)
        #expect(try await scenario.state() == .outcomeUnknown)
        #expect(await scenario.displayOutcomeWasUnknown() == true)
        #expect(await scenario.offeredFrameSerial() == 0)
        #expect(deliveredFrames.get().isEmpty)
        #expect(deliveredStates.get().last == .disconnected)
        #expect(ShotSafetyPolicy.reason(shot: try await scenario.state(), coffee: .disconnected) == .unknownAndDisconnected)
        #expect(!DeviceConnectionGate.mayConnectCoffee(
            state: try await scenario.state(),
            originalAddress: "AA:BB:CC:DD:EE:01",
            requestedAddress: "AA:BB:CC:DD:EE:02"
        ))
        #expect(DeviceConnectionGate.mayConnectCoffee(
            state: try await scenario.state(),
            originalAddress: "AA:BB:CC:DD:EE:01",
            requestedAddress: "AA:BB:CC:DD:EE:01"
        ))
    }

    @Test
    func mockScenarioClearPreventsPostClearCallbacksAndRaces() async throws {
        let scenarioClock = DeterministicClock(initialMs: 1_000)
        let owner = MockScenarioOwner()
        let deliveredFrames = LockedBox<[HoyiMessage]>([])
        let deliveredStates = LockedBox<[DeviceState]>([])
        let scenario = MockExtractionScenario(
            mockMode: true,
            clockOwned: { $0 == owner },
            hubAbsent: { true },
            clock: { scenarioClock.get() },
            deliverCoffeeFrame: { frame in deliveredFrames.mutate { $0.append(frame) } },
            deliverCoffeeState: { state in deliveredStates.mutate { $0.append(state) } }
        )
        try await scenario.install(owner: owner)

        let shotParams = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 1, slot: 7,
            temperatureC: 93, maximumWaterMl: 120, firstSegmentFlowMode: false,
            preinfusionSeconds: 0, target1: 0, target2: 0, target3: 0, target4: 0,
            firstFlowTenths: 100, firstDurationSeconds: 1, secondFlowTenths: 100,
            thirdFlowTenths: 100, fourthFlowTenths: 100
        )
        #expect(try await scenario.start(owner: owner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0))
        let pendingId = try #require(await scenario.pendingStartId())
        let empty = ByteFrame([])
        let frame: HoyiMessage = .extraction(ExtractionTelemetry(
            slotOrPhase: 8, elapsedSeconds: 1, pressureTenthsBar: 10, totalWaterTenthsMl: 10,
            brewTemperatureHundredthsC: 9300, flowTenthsMlPerSecond: 20, statusBits: 65,
            manualStageRaw: 0, raw: empty
        ))
        let sampleSettings = CoffeeSettings(
            firmwareMajor: 1, firmwareMinor: 1, firmwarePatch: 4, flags: 0x31,
            brewTemperatureC: 93, brewCompensationTenthsC: 0, steamTemperatureC: 120,
            standbyMinutes: 30, standbyTemperatureC: 80, cupCount: 1, filterFlags: 0, raw: empty
        )

        // Clear immediately and confirm every subsequent operation fails with zero callbacks.
        try await scenario.clear(owner: owner)
        #expect(await scenario.pendingStartId() == nil)
        #expect(await scenario.offeredFrameSerial() == 0)
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            _ = try await scenario.state()
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            _ = try await scenario.start(owner: owner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0)
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.stop(owner: owner)
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.completeStart(owner: owner, requestId: pendingId, result: .succeeded())
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.completeStop(owner: owner, requestId: pendingId, result: .succeeded())
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.coffeeState(owner: owner, state: .disconnected)
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.tick(owner: owner)
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.offerReadOnlySettings(owner: owner, settings: sampleSettings)
        }
        await #expect(throws: MockScenarioError.ownerMismatchOrNotInstalled) {
            try await scenario.offerCoffeeFrame(owner: owner, frame: frame)
        }
        #expect(deliveredFrames.get().isEmpty)
        #expect(deliveredStates.get().isEmpty)

        // Concurrent clear() vs offer/state/completeStart: once clear() returns, callback counts must freeze.
        for iteration in 0..<25 {
            deliveredFrames.set([])
            deliveredStates.set([])
            scenarioClock.set(Int64(10_000 + iteration * 100))
            try await scenario.install(owner: owner)
            #expect(try await scenario.start(owner: owner, parameters: shotParams, targetHundredthsGram: 0, compensationHundredthsGram: 0))
            let reqId = try #require(await scenario.pendingStartId())
            let postClearFrames = LockedBox<Int?>(nil)
            let postClearStates = LockedBox<Int?>(nil)

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    try? await scenario.completeStart(owner: owner, requestId: reqId, result: .succeeded())
                }
                group.addTask {
                    scenarioClock.set(Int64(10_050 + iteration * 100))
                    try? await scenario.offerCoffeeFrame(owner: owner, frame: frame)
                }
                group.addTask {
                    try? await scenario.coffeeState(owner: owner, state: .disconnected)
                }
                group.addTask {
                    try? await scenario.clear(owner: owner)
                    postClearFrames.set(deliveredFrames.get().count)
                    postClearStates.set(deliveredStates.get().count)
                }
            }
            #expect(postClearFrames.get() == deliveredFrames.get().count)
            #expect(postClearStates.get() == deliveredStates.get().count)
        }
    }

    @Test
    func unvalidatedSequenceDocumentsAreRejectedWithoutTrapping() {
        let validDraftId = "draft-00000000-0000-4000-8000-000000000001"
        let validFlowCurve = CustomCurveDocument(
            id: validDraftId,
            name: "Bad Inactive Stages",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [
                CustomCurveDocument.Stage(target: 40, waterTenthsMl: 200),
                CustomCurveDocument.Stage(target: 40, waterTenthsMl: 200),
            ],
            totalWaterLimitMl: 40,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [] // invalid: must have 4 - 2 = 2 inactive stages
            )
        )
        let badInactiveSeq = CurveSequenceDocument(
            id: "seq-preset-bad-inactive",
            name: "Bad Inactive",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: CurveSequenceDocument.CustomGroupConfig(
                steps: [CurveSequenceDocument.GroupStep(stepName: "S1", curve: validFlowCurve, repeatCount: 2, restAfterSeconds: 10)],
                groupRepeatCount: 1
            )
        )
        #expect(badInactiveSeq.buildRuns().isEmpty)
        #expect(throws: (any Error).self) {
            _ = try SequenceExecutionController(
                document: badInactiveSeq,
                shotId: "shot-bad-1",
                scaleMode: false,
                totalTargetHundredthsGram: 0,
                startedAtMs: 0
            )
        }

        // Negative pours must not trap on 0..<pours.
        let negPoursSeq = CurveSequenceDocument(
            id: "seq-preset-neg-pours",
            name: "Negative Pours",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: CurveSequenceDocument.AutoPourConfig(pours: -2, waterPerPourMl: 40, flowTenthsMlPerSecond: 0)
        )
        #expect(negPoursSeq.buildRuns().isEmpty)
        #expect(throws: (any Error).self) {
            _ = try SequenceExecutionController(
                document: negPoursSeq,
                shotId: "shot-bad-2",
                scaleMode: false,
                totalTargetHundredthsGram: 0,
                startedAtMs: 0
            )
        }

        // Negative groupRepeatCount / repeatCount must not trap.
        let validPressureCurve = CustomCurveDocument(
            id: validDraftId,
            name: "Pressure",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 40, waterTenthsMl: 200)],
            totalWaterLimitMl: 20
        )
        let negRepeatSeq = CurveSequenceDocument(
            id: "seq-preset-neg-repeat",
            name: "Negative Repeat",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: CurveSequenceDocument.CustomGroupConfig(
                steps: [CurveSequenceDocument.GroupStep(stepName: "P", curve: validPressureCurve, repeatCount: -1, restAfterSeconds: 10)],
                groupRepeatCount: -2
            )
        )
        #expect(negRepeatSeq.buildRuns().isEmpty)
        #expect(throws: (any Error).self) {
            _ = try SequenceExecutionController(
                document: negRepeatSeq,
                shotId: "shot-bad-3",
                scaleMode: false,
                totalTargetHundredthsGram: 0,
                startedAtMs: 0
            )
        }

        // flowRaw without configuration must NOT silently compile pseudo pressure parameters.
        let flowRawNoConfig = CustomCurveDocument(
            id: validDraftId,
            name: "Raw No Config",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .flowRaw,
            stages: [CustomCurveDocument.Stage(target: 40, waterTenthsMl: 200)],
            totalWaterLimitMl: 20,
            configuration: nil
        )
        let flowRawSeq = CurveSequenceDocument(
            id: "seq-preset-flow-raw",
            name: "Flow Raw",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: CurveSequenceDocument.CustomGroupConfig(
                steps: [CurveSequenceDocument.GroupStep(stepName: "R", curve: flowRawNoConfig, repeatCount: 2, restAfterSeconds: 10)],
                groupRepeatCount: 1
            )
        )
        #expect(flowRawSeq.buildRuns().isEmpty)
        #expect(throws: (any Error).self) {
            _ = try SequenceExecutionController(
                document: flowRawSeq,
                shotId: "shot-bad-4",
                scaleMode: false,
                totalTargetHundredthsGram: 0,
                startedAtMs: 0
            )
        }

        // Out-of-policy caller-supplied PlannedRun must be rejected by SequenceExecutionController.init.
        let validDoc = makeAutoPourSequence()
        let forgedParams = StartParameters(
            pressureLogic: false,
            variableFlowLogic: true,
            segmentCount: 2,
            slot: 7,
            temperatureC: 150, // violates 75...105 start policy
            maximumWaterMl: 40,
            firstSegmentFlowMode: true,
            preinfusionSeconds: 0,
            target1: 40,
            target2: 40,
            target3: 0,
            target4: 0,
            firstFlowTenths: 200,
            firstDurationSeconds: 0,
            secondFlowTenths: 200,
            thirdFlowTenths: 0,
            fourthFlowTenths: 0
        )
        let forgedRuns = [
            CurveSequenceDocument.PlannedRun(
                index: 0, totalRuns: 2, title: "1/2", parameters: forgedParams,
                desiredTemperatureC: 150, stepBoilerTemperatureTo: nil, plannedWaterMl: 40,
                estimatedPourSeconds: 10, minRestAfterSeconds: 10, cyclePeriodSeconds: nil, maxPressureTenthsBar: 0
            ),
            CurveSequenceDocument.PlannedRun(
                index: 1, totalRuns: 2, title: "2/2", parameters: forgedParams,
                desiredTemperatureC: 150, stepBoilerTemperatureTo: nil, plannedWaterMl: 40,
                estimatedPourSeconds: 10, minRestAfterSeconds: 0, cyclePeriodSeconds: nil, maxPressureTenthsBar: 0
            ),
        ]
        #expect(throws: (any Error).self) {
            _ = try SequenceExecutionController(
                document: validDoc,
                runs: forgedRuns,
                shotId: "shot-forged",
                scaleMode: false,
                totalTargetHundredthsGram: 0,
                startedAtMs: 0
            )
        }
    }
}
