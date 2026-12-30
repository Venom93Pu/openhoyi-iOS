import Foundation
import HoyiProtocol
import Testing
@testable import HoyiSession

@Suite("M5a Task 1: Safety Recovery Policies, ManualLeverOpening & Mock 30s Lever")
struct M5aSafetyAndLeverPolicyTests {
    private let emptyRaw = ByteFrame([])

    private func makeExtractionFrame(
        slotOrPhase: Int,
        manualStageRaw: Int,
        statusBits: Int = 0x40
    ) -> ExtractionTelemetry {
        ExtractionTelemetry(
            slotOrPhase: slotOrPhase,
            elapsedSeconds: 10,
            pressureTenthsBar: 85,
            totalWaterTenthsMl: 240,
            brewTemperatureHundredthsC: 9300,
            flowTenthsMlPerSecond: 20,
            statusBits: statusBits,
            manualStageRaw: manualStageRaw,
            raw: emptyRaw
        )
    }

    private func makeReadbackFacts(
        recoveryKind: MachineWriteRecoveryState.Kind? = .setting,
        recoveryMatchesConnectedDevice: Bool = true,
        connectedReady: Bool = true,
        downlinkControlUnresponsive: Bool = false,
        opaqueV2RecoveryFence: Bool = false,
        splitOwned: Bool = false,
        awakeClearIdleFresh: Bool = true,
        extractionActive: Bool = false,
        shotRecoveryPending: Bool = false,
        leverActive: Bool = false,
        otherWriteBusy: Bool = false,
        refreshBusy: Bool = false,
        canRefreshStaleSettings: Bool = true,
        specificRecoveryRefreshEligible: Bool = false,
        alreadyHasFreshEvidence: Bool = false,
        settingsState: SettingsWriteTracker.State = .idle,
        cupResetState: CupResetTracker.State = .idle,
        scheduleState: SleepScheduleWriteTracker.State = .idle,
        elapsedSinceObservedMs: Int64 = 3_500,
        elapsedSinceLastRefreshMs: Int64? = nil
    ) -> MachineWriteAutoClearPolicy.RecoveryReadbackRefreshFacts {
        MachineWriteAutoClearPolicy.RecoveryReadbackRefreshFacts(
            recoveryKind: recoveryKind,
            recoveryMatchesConnectedDevice: recoveryMatchesConnectedDevice,
            connectedReady: connectedReady,
            downlinkControlUnresponsive: downlinkControlUnresponsive,
            opaqueV2RecoveryFence: opaqueV2RecoveryFence,
            splitOwned: splitOwned,
            awakeClearIdleFresh: awakeClearIdleFresh,
            extractionActive: extractionActive,
            shotRecoveryPending: shotRecoveryPending,
            leverActive: leverActive,
            otherWriteBusy: otherWriteBusy,
            refreshBusy: refreshBusy,
            canRefreshStaleSettings: canRefreshStaleSettings,
            specificRecoveryRefreshEligible: specificRecoveryRefreshEligible,
            alreadyHasFreshEvidence: alreadyHasFreshEvidence,
            settingsState: settingsState,
            cupResetState: cupResetState,
            scheduleState: scheduleState,
            elapsedSinceObservedMs: elapsedSinceObservedMs,
            elapsedSinceLastRefreshMs: elapsedSinceLastRefreshMs
        )
    }

    // MARK: - #370 MachineWriteAutoClearPolicy

    @Test("classifyExtractionFrame classifies 0x40 pumping and 0x60 active bloom as extractionActive, 0x20 as brewWait, 0x00 as nil")
    func classifyExtractionFrameHandlesActiveBloomAndTail() {
        #expect(MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen: true, brewWait: false) == .extractionActive)
        #expect(MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen: true, brewWait: true) == .extractionActive)
        #expect(MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen: false, brewWait: true) == .extractionBrewWait)
        #expect(MachineWriteAutoClearPolicy.classifyExtractionFrame(valveOpen: false, brewWait: false) == nil)
    }

    @Test("shouldRequestRecoveryReadback enforces 3.5s grace, 15s cooldown, allowed kinds, tracker states, and all safety gates")
    func shouldRequestRecoveryReadbackEnforcesGraceCooldownAndSafetyGates() {
        #expect(MachineWriteAutoClearPolicy.recoveryReadbackGraceMs == 3_500)
        #expect(MachineWriteAutoClearPolicy.recoveryReadbackCooldownMs == 15_000)

        // Eligible baseline for all 3 readback-refreshable kinds in IDLE and UNKNOWN tracker states
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .setting, settingsState: .idle)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .setting, settingsState: .unknown)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .cupReset, cupResetState: .idle)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .cupReset, cupResetState: .unknown)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .sleepSchedule, scheduleState: .idle)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .sleepSchedule, scheduleState: .unknown)))

        // Non-eligible kinds are strictly rejected
        for disallowed in [nil, MachineWriteRecoveryState.Kind.sleepNow, .brewWait, .unknown] {
            #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: disallowed)))
        }

        // Grace and cooldown boundary precision
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(elapsedSinceObservedMs: 3_499)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(elapsedSinceObservedMs: 3_500)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(elapsedSinceLastRefreshMs: 14_999)))
        #expect(MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(elapsedSinceLastRefreshMs: 15_000)))

        // Non-eligible tracker states (in-flight or terminal) rejected
        for busyOrDone in [SettingsWriteTracker.State.writing, .waitingReadback, .confirmed, .failed, .reconciled] {
            #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .setting, settingsState: busyOrDone)))
        }
        for busyOrDone in [CupResetTracker.State.writing, .waitingZero, .confirmed, .failed, .reconciled] {
            #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .cupReset, cupResetState: busyOrDone)))
        }
        for busyOrDone in [SleepScheduleWriteTracker.State.writing, .waitingReadback, .confirmed, .failed, .reconciled] {
            #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryKind: .sleepSchedule, scheduleState: busyOrDone)))
        }

        // Every safety & busy gate individually blocks readback refresh
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(recoveryMatchesConnectedDevice: false)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(connectedReady: false)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(downlinkControlUnresponsive: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(opaqueV2RecoveryFence: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(splitOwned: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(awakeClearIdleFresh: false)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(extractionActive: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(shotRecoveryPending: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(leverActive: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(otherWriteBusy: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(refreshBusy: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(canRefreshStaleSettings: false)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(specificRecoveryRefreshEligible: true)))
        #expect(!MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(makeReadbackFacts(alreadyHasFreshEvidence: true)))
    }

    // MARK: - #370 SleepScheduleFreshness.hasLiveReadbackPair (0xFF blank EEPROM)

    @Test("SleepScheduleFreshness.hasLiveReadbackPair accepts fresh 0xFF blank EEPROM and configured pairs while rejecting stale or corrupt pairs")
    func sleepScheduleFreshnessAcceptsBlankFactoryEeprom() {
        let blankDay7F = SleepDay(sleepHour: 0x7F, sleepMinute: 0xFF, wakeHour: 0xFF, wakeMinute: 0xFF)
        let blankDayFF = SleepDay(sleepHour: 0xFF, sleepMinute: 0xFF, wakeHour: 0xFF, wakeMinute: 0xFF)
        let firstBlank = SleepPart(firstDaySundayIndex: 0, enabledBits: 0xFE, days: [blankDay7F, blankDayFF, blankDay7F, blankDayFF], raw: emptyRaw)
        let secondBlank = SleepPart(firstDaySundayIndex: 4, enabledBits: nil, days: [blankDayFF, blankDay7F, blankDayFF], raw: emptyRaw)

        // Blank EEPROM is NOT a configured schedule (`isFresh == false`), but IS a valid live readback pair!
        #expect(!SleepScheduleFreshness.isFresh(first: firstBlank, firstAtMs: 1_000, second: secondBlank, secondAtMs: 1_500, nowMs: 2_000))
        #expect(SleepScheduleFreshness.hasLiveReadbackPair(first: firstBlank, firstAtMs: 1_000, second: secondBlank, secondAtMs: 1_500, nowMs: 2_000))

        // Stale or gap > 10s or reversed timestamps still rejected
        #expect(!SleepScheduleFreshness.hasLiveReadbackPair(first: firstBlank, firstAtMs: 1_000, second: secondBlank, secondAtMs: 11_001, nowMs: 11_001))
        #expect(!SleepScheduleFreshness.hasLiveReadbackPair(first: firstBlank, firstAtMs: 2_000, second: secondBlank, secondAtMs: 1_500, nowMs: 2_500))
        #expect(!SleepScheduleFreshness.hasLiveReadbackPair(first: firstBlank, firstAtMs: 1_000, second: secondBlank, secondAtMs: 1_500, nowMs: 181_001))

        // Valid configured schedule passes both `isFresh` and `hasLiveReadbackPair`
        let validDay = SleepDay(sleepHour: 23, sleepMinute: 0, wakeHour: 7, wakeMinute: 30)
        let firstValid = SleepPart(firstDaySundayIndex: 0, enabledBits: 0x7E, days: Array(repeating: validDay, count: 4), raw: emptyRaw)
        let secondValid = SleepPart(firstDaySundayIndex: 4, enabledBits: nil, days: Array(repeating: validDay, count: 3), raw: emptyRaw)
        #expect(SleepScheduleFreshness.isFresh(first: firstValid, firstAtMs: 1_000, second: secondValid, secondAtMs: 1_500, nowMs: 2_000))
        #expect(SleepScheduleFreshness.hasLiveReadbackPair(first: firstValid, firstAtMs: 1_000, second: secondValid, secondAtMs: 1_500, nowMs: 2_000))

        // Corrupt non-0xFF invalid time is rejected by both
        let corruptDay = SleepDay(sleepHour: 25, sleepMinute: 99, wakeHour: 40, wakeMinute: 80)
        let firstCorrupt = SleepPart(firstDaySundayIndex: 0, enabledBits: 0x00, days: Array(repeating: corruptDay, count: 4), raw: emptyRaw)
        let secondCorrupt = SleepPart(firstDaySundayIndex: 4, enabledBits: nil, days: Array(repeating: corruptDay, count: 3), raw: emptyRaw)
        #expect(!SleepScheduleFreshness.hasLiveReadbackPair(first: firstCorrupt, firstAtMs: 1_000, second: secondCorrupt, secondAtMs: 1_500, nowMs: 2_000))
    }

    // MARK: - #371 MachineRecoveryWarningPolicy & AutomaticConnectionGate

    @Test("MachineRecoveryWarningPolicy silences 4 quiet non-safety kinds while preserving brewWait and corrupt unknown")
    func machineRecoveryWarningPolicySilencesQuietKinds() {
        let quietKinds: [MachineWriteRecoveryState.Kind] = [.setting, .cupReset, .sleepSchedule, .sleepNow]
        let allPrepStates: [BrewPreparation.State] = [.idle, .writing, .waitingTemp, .ready, .cancelling, .cancelWritten, .failed, .unknown]

        for kind in quietKinds {
            #expect(MachineRecoveryWarningPolicy.isQuietNonSafety(kind))
            for prep in allPrepStates {
                #expect(MachineRecoveryWarningPolicy.warningKind(kind: kind, preparation: prep, consumedByActiveShot: false) == nil)
                #expect(MachineRecoveryWarningPolicy.warningKind(kind: kind, preparation: prep, consumedByActiveShot: true) == nil)
            }
        }

        #expect(!MachineRecoveryWarningPolicy.isQuietNonSafety(.brewWait))
        #expect(!MachineRecoveryWarningPolicy.isQuietNonSafety(.unknown))
        #expect(!MachineRecoveryWarningPolicy.isQuietNonSafety(nil))

        // brewWait hidden during normal preheat or when consumed by active shot, visible otherwise
        for normalPrep in [BrewPreparation.State.writing, .waitingTemp, .ready] {
            #expect(MachineRecoveryWarningPolicy.warningKind(kind: .brewWait, preparation: normalPrep, consumedByActiveShot: false) == nil)
        }
        for abnormalPrep in [BrewPreparation.State.idle, .cancelling, .cancelWritten, .failed, .unknown] {
            #expect(MachineRecoveryWarningPolicy.warningKind(kind: .brewWait, preparation: abnormalPrep, consumedByActiveShot: false) == .brewWait)
            #expect(MachineRecoveryWarningPolicy.warningKind(kind: .brewWait, preparation: abnormalPrep, consumedByActiveShot: true) == nil)
        }

        // Corrupt UNKNOWN record is NEVER suppressed
        for prep in allPrepStates {
            #expect(MachineRecoveryWarningPolicy.warningKind(kind: .unknown, preparation: prep, consumedByActiveShot: false) == .unknown)
            #expect(MachineRecoveryWarningPolicy.warningKind(kind: .unknown, preparation: prep, consumedByActiveShot: true) == .unknown)
        }
        #expect(MachineRecoveryWarningPolicy.warningKind(kind: nil, preparation: .idle) == nil)
    }

    @Test("AutomaticConnectionGate exempts idle quiet non-safety kinds while blocking ordinaryWorkBusy and safety kinds")
    func automaticConnectionGateExemptsIdleQuietKinds() {
        let quietKinds: [MachineWriteRecoveryState.Kind] = [.setting, .cupReset, .sleepSchedule, .sleepNow]
        for kind in quietKinds {
            for role in [DeviceRole.coffee, .scale] {
                #expect(AutomaticConnectionGate.allows(
                    role: role,
                    runtimeIsLive: true,
                    enabled: true,
                    paused: false,
                    foregroundActive: true,
                    manualScanning: false,
                    shot: .idle,
                    shotRecoveryPending: false,
                    machineWriteRecoveryKind: kind,
                    ordinaryWorkBusy: false,
                    brewPreparationState: .idle
                ))
                // Active in-flight write (ordinaryWorkBusy == true) still blocks auto-reconnect
                #expect(!AutomaticConnectionGate.allows(
                    role: role,
                    runtimeIsLive: true,
                    enabled: true,
                    paused: false,
                    foregroundActive: true,
                    manualScanning: false,
                    shot: .idle,
                    shotRecoveryPending: false,
                    machineWriteRecoveryKind: kind,
                    ordinaryWorkBusy: true,
                    brewPreparationState: .idle
                ))
            }
        }

        // Safety kinds (.unknown and idle .brewWait) strictly remain blocked
        for safetyKind in [MachineWriteRecoveryState.Kind.unknown, .brewWait] {
            for role in [DeviceRole.coffee, .scale] {
                #expect(!AutomaticConnectionGate.allows(
                    role: role,
                    runtimeIsLive: true,
                    enabled: true,
                    paused: false,
                    foregroundActive: true,
                    manualScanning: false,
                    shot: .idle,
                    shotRecoveryPending: false,
                    machineWriteRecoveryKind: safetyKind,
                    ordinaryWorkBusy: false,
                    brewPreparationState: .idle
                ))
            }
        }
    }

    // MARK: - #370 PassiveRecoveryResolution

    @Test("PassiveRecoveryResolution clears stale manualSafetyKey on successful clear and sets clearFailedKey on failure")
    func passiveRecoveryResolutionClearsStaleManualSafety() {
        #expect(
            PassiveRecoveryResolution.nextManualSafetyKey(
                currentKey: "service_event_shot_clear_failed",
                cleared: true,
                shotRecoveryStillPending: false,
                clearFailedKey: "service_event_shot_clear_failed"
            ) == nil
        )
        #expect(
            PassiveRecoveryResolution.nextManualSafetyKey(
                currentKey: "existing_key",
                cleared: true,
                shotRecoveryStillPending: true,
                clearFailedKey: "service_event_shot_clear_failed"
            ) == "existing_key"
        )
        #expect(
            PassiveRecoveryResolution.nextManualSafetyKey(
                currentKey: nil,
                cleared: false,
                shotRecoveryStillPending: true,
                clearFailedKey: "service_event_shot_clear_failed"
            ) == "service_event_shot_clear_failed"
        )
    }

    // MARK: - #379 ManualLeverOpening

    @Test("ManualLeverOpening extracts 0..100 ONLY for slot 6/7 with valveOpen && !brewWait and returns nil for auto/slot 9")
    func manualLeverOpeningStrictlyGuardsSlotsAndFlags() {
        for slot in [6, 7] {
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 0)) == 0)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 3)) == 3)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 68)) == 68)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 100)) == 100)

            // Out-of-range byte[12] rejected
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: -1)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 101)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 0xFF)) == nil)

            // Non-brewing or brewWait flags rejected
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 50, statusBits: 0x00)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 50, statusBits: 0x20)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: slot, manualStageRaw: 50, statusBits: 0x60)) == nil)
        }

        // Auto slots 0..5, 8 and right-lever auto slot 9 reuse byte[12] as target temperature (°C)
        for autoSlot in [0, 1, 2, 3, 4, 5, 8, 9] {
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: autoSlot, manualStageRaw: 93)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: autoSlot, manualStageRaw: 50)) == nil)
            #expect(ManualLeverOpening.extractPercent(makeExtractionFrame(slotOrPhase: autoSlot, manualStageRaw: 0)) == nil)
        }
    }

    // MARK: - #379 MockDeviceRuntime 30s Manual Left Lever

    @Test("MockDeviceRuntime simulates 30s left-lever profile (3% -> 85% -> 12%, slot 7, 0x40) and stops cleanly")
    func mockRuntimeSimulates30sLeftLeverExtraction() async {
        // Piecewise curve verification
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: -500) == 3)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 0) == 3)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 2_000) == 35)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 4_000) == 35)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 7_500) == 85)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 11_000) == 85)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 14_500) == 68)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 22_500) == 42)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 30_000) == 12)
        #expect(MockDeviceRuntime.manualLeverOpeningAt(elapsedMs: 45_000) == 12)

        let runtime = MockDeviceRuntime(clock: { 10_000 })
        #expect(await runtime.manualLeverActive == false)
        #expect(await runtime.startManualLever(nowMs: 10_000) == nil)
        #expect(await runtime.manualLeverActive == true)

        // Concurrent settings change or second lever start blocked while manual lever active
        #expect(await runtime.changeSetting(.brewTemperature(celsius: 94)) == .shotRunning)
        #expect(await runtime.startManualLever(nowMs: 10_500) == .shotRunning)

        // Sample at t=0s -> opening 3%, slot 7, statusBits 0x40
        let snap0 = await runtime.sample(now: 10_000)
        guard case .extraction(let ext0) = snap0.coffee else {
            Issue.record("Expected extraction frame at t=0")
            return
        }
        #expect(ext0.slotOrPhase == 7)
        #expect(ext0.statusBits == 0x40)
        #expect(ManualLeverOpening.extractPercent(ext0) == 3)

        // Advance in 500ms steps through peak (t=10s -> 85%) and taper (t=29.5s -> ~15%)
        var sawPeak85 = false
        var maxWater = 0
        var maxWeight = 0
        for step in 1..<60 {
            let t = Int64(10_000 + step * 500)
            let snap = await runtime.sample(now: t)
            guard case .extraction(let ext) = snap.coffee else {
                Issue.record("Expected extraction frame at step \(step)")
                continue
            }
            #expect(ext.slotOrPhase == 7)
            #expect(ext.statusBits == 0x40)
            if ManualLeverOpening.extractPercent(ext) == 85 {
                sawPeak85 = true
            }
            maxWater = max(maxWater, ext.totalWaterTenthsMl)
            maxWeight = max(maxWeight, snap.scaleObservation?.hundredthsGram ?? 0)
        }
        #expect(sawPeak85)
        #expect(maxWater > 400)
        #expect(maxWeight > 2_000)

        // At t=30s, auto-stops cleanly into IdleTelemetry
        let snapEnd = await runtime.sample(now: 40_000)
        #expect(await runtime.manualLeverActive == false)
        if case .idle = snapEnd.coffee {
            // Expected
        } else {
            Issue.record("Expected idle telemetry after 30s manual lever end")
        }

        // Manual stop mid-shot transitions immediately into IdleTelemetry
        #expect(await runtime.startManualLever(nowMs: 50_000) == nil)
        _ = await runtime.sample(now: 55_000)
        await runtime.stopManualLever()
        #expect(await runtime.manualLeverActive == false)
        let afterManualStop = await runtime.sample(now: 55_200)
        if case .idle = afterManualStop.coffee {
            // Expected
        } else {
            Issue.record("Expected idle telemetry immediately after stopManualLever()")
        }
    }
}
