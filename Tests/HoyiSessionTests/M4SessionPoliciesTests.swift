import Foundation
import Testing
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("M4 Session Policies: BoilerTargetSteps, AutomaticSettingsRefresh & AutomaticConnectionGate")
struct M4SessionPoliciesTests {
    // MARK: - BoilerTargetSteps

    @Test("boilerTargetStepsCoalescesRapidTapsAndKeepsInFlightImmutable")
    func boilerTargetStepsCoalescesRapidTapsAndKeepsInFlightImmutable() {
        let steps = BoilerTargetSteps()

        // No active session -> steps are rejected.
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == false)
        #expect(steps.setTarget(boiler: .brew, value: 93) == false)

        steps.sessionChanged(1)

        // Rapid +1 / +1 / +1 from observed 92 -> coalesces cleanly to 95 in place.
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == true)
        #expect(steps.target(for: .brew, observed: 92) == 93)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == true)
        #expect(steps.target(for: .brew, observed: 92) == 94)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == true)
        #expect(steps.target(for: .brew, observed: 92) == 95)
        #expect(steps.feedback(for: .brew) == .queued)
        #expect(steps.active == true)

        // Only one write is dispatched at a time, using the coalesced value 95.
        let first = steps.next()
        #expect(first == BoilerTargetSteps.Request(boiler: .brew, value: 95))
        #expect(steps.inFlight == first)
        #expect(steps.feedback(for: .brew) == .confirming)
        #expect(steps.next() == nil)

        // Further taps while in-flight queue behind without mutating inFlight.
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == true)
        #expect(steps.step(boiler: .steam, delta: 1, observed: 125) == true)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 92) == true)
        #expect(steps.inFlight == BoilerTargetSteps.Request(boiler: .brew, value: 95))
        #expect(steps.target(for: .brew, observed: 92) == 97)
        #expect(steps.target(for: .steam, observed: 125) == 126)
        #expect(steps.feedback(for: .brew) == .queued)
        #expect(steps.feedback(for: .steam) == .queued)
        #expect(steps.next() == nil)

        // Writing / waitingReadback keep inFlight intact.
        steps.observe(change: .brewTemperature(celsius: 95), state: .writing)
        steps.observe(change: .brewTemperature(celsius: 95), state: .waitingReadback)
        #expect(steps.inFlight == first)

        // Confirming 95 releases the slot; insertion order dispatches brew (97) before steam (126).
        steps.observe(change: .brewTemperature(celsius: 95), state: .confirmed)
        #expect(steps.inFlight == nil)

        let second = steps.next()
        #expect(second == BoilerTargetSteps.Request(boiler: .brew, value: 97))
        steps.observe(change: .brewTemperature(celsius: 97), state: .confirmed)

        let third = steps.next()
        #expect(third == BoilerTargetSteps.Request(boiler: .steam, value: 126))
        steps.observe(change: .steamTemperature(celsius: 126), state: .confirmed)

        #expect(steps.active == false)
        #expect(steps.next() == nil)
        #expect(steps.target(for: .brew, observed: 97) == 97)
        #expect(steps.feedback(for: .brew) == nil)
    }

    @Test("boilerTargetStepsStopsOnFailedAndUnknownAndRecoversViaBaselineOrAcknowledgement")
    func boilerTargetStepsStopsOnFailedAndUnknownAndRecoversViaBaselineOrAcknowledgement() {
        let steps = BoilerTargetSteps()
        steps.sessionChanged(42)

        // Out-of-bounds and invalid deltas are rejected.
        #expect(BoilerTargetSteps.Boiler.brew.steppedTarget(target: 105, delta: 1) == nil)
        #expect(BoilerTargetSteps.Boiler.brew.steppedTarget(target: 75, delta: -1) == nil)
        #expect(BoilerTargetSteps.Boiler.brew.steppedTarget(target: 92, delta: 2) == nil)
        #expect(BoilerTargetSteps.Boiler.steam.steppedTarget(target: 145, delta: 1) == nil)
        #expect(BoilerTargetSteps.Boiler.steam.steppedTarget(target: 110, delta: -1) == nil)
        #expect(steps.setTarget(boiler: .brew, value: 106) == false)
        #expect(steps.setTarget(boiler: .steam, value: 109) == false)

        // 1) FAILED with unsent same-boiler + other-boiler queued intents.
        #expect(steps.setTarget(boiler: .brew, value: 94) == true)
        let req1 = steps.next()
        #expect(req1 == BoilerTargetSteps.Request(boiler: .brew, value: 94))
        #expect(steps.setTarget(boiler: .brew, value: 95) == true)
        #expect(steps.setTarget(boiler: .steam, value: 130) == true)

        steps.observe(change: .brewTemperature(celsius: 94), state: .failed)
        #expect(steps.active == false)
        #expect(steps.uncertain == false)
        #expect(steps.feedback(for: .brew) == .failedWithUnsent)
        #expect(steps.feedback(for: .steam) == .notSent)

        // After .failed (not uncertain), user may retry new taps immediately.
        #expect(steps.setTarget(boiler: .brew, value: 94) == true)
        #expect(steps.feedback(for: .brew) == .queued)
        _ = steps.next()
        #expect(steps.setTarget(boiler: .brew, value: 95) == true)
        #expect(steps.setTarget(boiler: .steam, value: 132) == true)

        // 2) UNKNOWN stops queue, marks uncertain, blocks further taps until proven or acknowledged.
        steps.observe(change: .brewTemperature(celsius: 94), state: .unknown)
        #expect(steps.active == false)
        #expect(steps.uncertain == true)
        #expect(steps.feedback(for: .brew) == .unknownWithUnsent)
        #expect(steps.feedback(for: .steam) == .notSent)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 94) == false)
        #expect(steps.setTarget(boiler: .steam, value: 131) == false)

        // proveNewBaseline rejects wrong sessionKey or non-increasing serial.
        #expect(steps.proveNewBaseline(sessionKey: 99, serialBefore: 5, serialAfter: 6) == false)
        #expect(steps.proveNewBaseline(sessionKey: 42, serialBefore: 5, serialAfter: 5) == false)
        #expect(steps.uncertain == true)

        // Genuine newer 0x83 baseline clears uncertain and downgrades unknownWithUnsent -> notSent.
        #expect(steps.proveNewBaseline(sessionKey: 42, serialBefore: 5, serialAfter: 6) == true)
        #expect(steps.uncertain == false)
        #expect(steps.refreshedAfterUnknown == true)
        #expect(steps.feedback(for: .brew) == .notSent)
        #expect(steps.feedback(for: .steam) == .notSent)

        // 3) Session change while active triggers .unknown; acknowledgeCleared clears uncertain + notices.
        #expect(steps.setTarget(boiler: .brew, value: 93) == true)
        _ = steps.next()
        steps.sessionChanged(43)
        #expect(steps.uncertain == true)
        #expect(steps.feedback(for: .brew) == .unknown)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 93) == false)

        steps.acknowledgeCleared()
        #expect(steps.uncertain == false)
        #expect(steps.feedback(for: .brew) == nil)
        #expect(steps.step(boiler: .brew, delta: 1, observed: 93) == true)
    }

    // MARK: - AutomaticSettingsRefresh

    @Test("automaticSettingsRefreshEnforcesPassiveGraceCooldownProactiveThresholdAndSafeReset")
    func automaticSettingsRefreshEnforcesPassiveGraceCooldownProactiveThresholdAndSafeReset() {
        let refresh = AutomaticSettingsRefresh()

        // Proactive threshold is 160_000ms (20s before 180s SettingsFreshness expiry).
        #expect(AutomaticSettingsRefresh.passiveGraceMs == 350)
        #expect(AutomaticSettingsRefresh.autoRetryCooldownMs == 30_000)
        #expect(AutomaticSettingsRefresh.explicitRetryCooldownMs == 2_000)
        #expect(AutomaticSettingsRefresh.proactiveRefreshLeadMs == 20_000)

        #expect(refresh.shouldProactivelyRefresh(settingsObservedAtMs: 1_000, nowMs: 160_999) == false)
        #expect(refresh.shouldProactivelyRefresh(settingsObservedAtMs: 1_000, nowMs: 161_000) == true)
        #expect(refresh.shouldProactivelyRefresh(settingsObservedAtMs: 1_000, nowMs: 200_000) == true)
        #expect(refresh.shouldProactivelyRefresh(settingsObservedAtMs: nil, nowMs: 5_000) == true)
        #expect(refresh.shouldProactivelyRefresh(settingsObservedAtMs: 10_000, nowMs: 9_000) == true)

        // Passive grace window: 350ms continuous safe polling before first auto claim.
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_000, safe: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_349, safe: true) == false)

        // Dropping safe=false resets the passive grace window.
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_350, safe: false) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_400, safe: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_749, safe: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 1_750, safe: true) == true)
        #expect(refresh.hasSpent(generation: 1, observationSerial: 7) == true)

        // 30_000ms auto retry cooldown blocks immediate re-claims even for a newer observation.
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 31_749, safe: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 8, nowMs: 31_749, safe: true) == false)

        // Explicit retry honors shorter 2_000ms cooldown and bypasses passive grace.
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 3_749, safe: true, explicit: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 3_750, safe: true, explicit: true) == true)

        // Auto retry succeeds once 30_000ms have elapsed since the last read (3_750 + 30_000 = 33_750).
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 33_749, safe: true) == false)
        #expect(refresh.claim(generation: 1, observationSerial: 7, nowMs: 33_750, safe: true) == true)

        // Generation switch or reset clears cooldown and restarts passive grace cleanly.
        #expect(refresh.claim(generation: 2, observationSerial: 1, nowMs: 34_000, safe: true) == false)
        #expect(refresh.claim(generation: 2, observationSerial: 1, nowMs: 34_350, safe: true) == true)

        refresh.reset()
        #expect(refresh.hasSpent(generation: 2, observationSerial: 1) == false)
        #expect(refresh.claim(generation: 2, observationSerial: 1, nowMs: 35_000, safe: true) == false)
        #expect(refresh.claim(generation: 2, observationSerial: 1, nowMs: 35_350, safe: true) == true)
    }

    // MARK: - AutomaticConnectionGate

    @Test("automaticConnectionGateEnforcesMockExtractionScanAndStudioPreheatRules")
    func automaticConnectionGateEnforcesMockExtractionScanAndStudioPreheatRules() {
        func check(
            role: DeviceRole,
            runtimeIsLive: Bool = true,
            enabled: Bool = true,
            paused: Bool = false,
            foregroundActive: Bool = true,
            manualScanning: Bool = false,
            shot: ExtractionState = .idle,
            shotRecoveryPending: Bool = false,
            machineWriteRecoveryKind: MachineWriteRecoveryState.Kind? = nil,
            ordinaryWorkBusy: Bool = false,
            brewPreparationState: BrewPreparation.State = .idle
        ) -> Bool {
            AutomaticConnectionGate.allows(
                role: role,
                runtimeIsLive: runtimeIsLive,
                enabled: enabled,
                paused: paused,
                foregroundActive: foregroundActive,
                manualScanning: manualScanning,
                shot: shot,
                shotRecoveryPending: shotRecoveryPending,
                machineWriteRecoveryKind: machineWriteRecoveryKind,
                ordinaryWorkBusy: ordinaryWorkBusy,
                brewPreparationState: brewPreparationState
            )
        }

        // Baseline ready foreground live state allows both roles.
        #expect(check(role: .coffee) == true)
        #expect(check(role: .scale) == true)

        // Mock mode strictly blocks both roles.
        #expect(check(role: .coffee, runtimeIsLive: false) == false)
        #expect(check(role: .scale, runtimeIsLive: false) == false)

        // Disabled, paused, manual scan, or ordinary work busy strictly blocks both roles.
        #expect(check(role: .coffee, enabled: false) == false)
        #expect(check(role: .scale, enabled: false) == false)
        #expect(check(role: .coffee, paused: true) == false)
        #expect(check(role: .scale, paused: true) == false)
        #expect(check(role: .coffee, manualScanning: true) == false)
        #expect(check(role: .scale, manualScanning: true) == false)
        #expect(check(role: .coffee, ordinaryWorkBusy: true) == false)
        #expect(check(role: .scale, ordinaryWorkBusy: true) == false)

        // Active extraction states block both roles.
        for activeShot in [ExtractionState.starting, .running, .stopRequested] {
            #expect(check(role: .coffee, shot: activeShot) == false)
            #expect(check(role: .scale, shot: activeShot) == false)
        }

        // Unsettled outcomeUnknown allows coffee recovery even in background, but blocks scale.
        #expect(check(role: .coffee, foregroundActive: false, shot: .outcomeUnknown) == true)
        #expect(check(role: .scale, foregroundActive: true, shot: .outcomeUnknown) == false)
        #expect(check(role: .coffee, foregroundActive: false, shot: .idle) == false)
        #expect(check(role: .scale, foregroundActive: false, shot: .idle) == false)

        // Shot recovery pending blocks scale.
        #expect(check(role: .scale, shotRecoveryPending: true) == false)

        // Normal Studio preheat (writing / waitingTemp / ready) allows scale, blocks coffee.
        for preheatState in [BrewPreparation.State.writing, .waitingTemp, .ready] {
            #expect(check(role: .coffee, brewPreparationState: preheatState) == false)
            #expect(check(role: .scale, brewPreparationState: preheatState) == true)
            #expect(
                check(
                    role: .scale,
                    machineWriteRecoveryKind: .brewWait,
                    brewPreparationState: preheatState
                ) == true
            )
            // Quiet residual .setting never deadlocks scale auto-reconnect; corrupt .unknown still blocks.
            #expect(
                check(
                    role: .scale,
                    machineWriteRecoveryKind: .setting,
                    brewPreparationState: preheatState
                ) == true
            )
            #expect(
                check(
                    role: .scale,
                    machineWriteRecoveryKind: .unknown,
                    brewPreparationState: preheatState
                ) == false
            )
        }

        // Unresolved or cancelling preheat blocks both coffee and scale.
        for abnormalPreheat in [BrewPreparation.State.cancelling, .cancelWritten, .failed, .unknown] {
            #expect(check(role: .coffee, brewPreparationState: abnormalPreheat) == false)
            #expect(check(role: .scale, brewPreparationState: abnormalPreheat) == false)
            #expect(
                check(
                    role: .scale,
                    machineWriteRecoveryKind: .brewWait,
                    brewPreparationState: abnormalPreheat
                ) == false
            )
        }

        // Leftover .brewWait recovery marker while brewPreparation is .idle blocks both roles.
        #expect(check(role: .coffee, machineWriteRecoveryKind: .brewWait, brewPreparationState: .idle) == false)
        #expect(check(role: .scale, machineWriteRecoveryKind: .brewWait, brewPreparationState: .idle) == false)
    }

    // MARK: - AutoConnectRolePolicy

    @Test("autoConnectRolePolicyEnforcesFiveMinutePauseBackoffScheduleAndReset")
    func autoConnectRolePolicyEnforcesFiveMinutePauseBackoffScheduleAndReset() {
        #expect(AutoConnectRolePolicy.manualDisconnectPauseMs == 300_000)
        #expect(AutoConnectRolePolicy.retryBackoffScheduleMs == [5_000, 15_000, 30_000])

        var policy = AutoConnectRolePolicy()
        #expect(policy.isPaused(nowMs: 10_000) == false)
        #expect(policy.remainingPauseMs(nowMs: 10_000) == nil)
        #expect(policy.canAttemptNow(nowMs: 10_000) == true)

        // Manual disconnect pauses for exactly 5 minutes (300_000 ms).
        policy.pauseForManualDisconnect(nowMs: 10_000)
        #expect(policy.isPaused(nowMs: 10_000) == true)
        #expect(policy.remainingPauseMs(nowMs: 10_000) == 300_000)
        #expect(policy.canAttemptNow(nowMs: 10_000) == false)
        #expect(policy.isPaused(nowMs: 309_999) == true)
        #expect(policy.remainingPauseMs(nowMs: 309_999) == 1)
        #expect(policy.canAttemptNow(nowMs: 309_999) == false)

        // Pause expires cleanly at 310_000ms.
        #expect(policy.isPaused(nowMs: 310_000) == false)
        #expect(policy.remainingPauseMs(nowMs: 310_000) == nil)
        #expect(policy.canAttemptNow(nowMs: 310_000) == true)

        // Dispatch anti-storm cooldown blocks duplicate immediate triggers for 5s.
        policy.recordAttemptDispatched(nowMs: 310_000)
        #expect(policy.canAttemptNow(nowMs: 314_999) == false)
        #expect(policy.canAttemptNow(nowMs: 315_000) == true)

        // Failure backoff schedule: 5s -> 15s -> 30s -> 30s cap.
        policy.recordFailure(nowMs: 400_000)
        #expect(policy.consecutiveFailures == 1)
        #expect(policy.canAttemptNow(nowMs: 404_999) == false)
        #expect(policy.canAttemptNow(nowMs: 405_000) == true)

        policy.recordFailure(nowMs: 405_000)
        #expect(policy.consecutiveFailures == 2)
        #expect(policy.canAttemptNow(nowMs: 419_999) == false)
        #expect(policy.canAttemptNow(nowMs: 420_000) == true)

        policy.recordFailure(nowMs: 420_000)
        #expect(policy.consecutiveFailures == 3)
        #expect(policy.canAttemptNow(nowMs: 449_999) == false)
        #expect(policy.canAttemptNow(nowMs: 450_000) == true)

        policy.recordFailure(nowMs: 450_000)
        #expect(policy.consecutiveFailures == 4)
        #expect(policy.canAttemptNow(nowMs: 479_999) == false)
        #expect(policy.canAttemptNow(nowMs: 480_000) == true)

        // Manual reconnect / connected clears pause and backoff immediately.
        policy.pauseForManualDisconnect(nowMs: 480_000)
        #expect(policy.isPaused(nowMs: 480_001) == true)
        policy.recordConnected()
        #expect(policy.isPaused(nowMs: 480_001) == false)
        #expect(policy.consecutiveFailures == 0)
        #expect(policy.nextAllowedAttemptAtMs == nil)
        #expect(policy.canAttemptNow(nowMs: 480_001) == true)
    }

    @Test("autoConnectRolePolicySupportsConnectTimeoutFastRetryAndRequestSoonWithoutBypassingPause")
    func autoConnectRolePolicySupportsConnectTimeoutFastRetryAndRequestSoonWithoutBypassingPause() {
        #expect(AutoConnectRolePolicy.unreachableRetryDelayMs == 3_000)

        var policy = AutoConnectRolePolicy()

        // Repeated unreachable connect timeouts (machine powered off) stay at crisp 3s foreground cadence
        // instead of escalating to a 30s blind gap.
        policy.recordConnectTimeout(nowMs: 22_000)
        #expect(policy.consecutiveFailures == 0)
        #expect(policy.canAttemptNow(nowMs: 24_999) == false)
        #expect(policy.canAttemptNow(nowMs: 25_000) == true)

        policy.recordConnectTimeout(nowMs: 47_000)
        policy.recordConnectTimeout(nowMs: 72_000)
        policy.recordConnectTimeout(nowMs: 97_000)
        #expect(policy.consecutiveFailures == 0)
        #expect(policy.canAttemptNow(nowMs: 99_999) == false)
        #expect(policy.canAttemptNow(nowMs: 100_000) == true)

        // General failure backoff still escalates to 30s, but foreground / sibling wakeup (`requestSoon`)
        // shortens backoff immediately while NEVER overriding the 5-minute manual disconnect pause.
        policy.recordFailure(nowMs: 200_000)
        policy.recordFailure(nowMs: 205_000)
        policy.recordFailure(nowMs: 220_000)
        #expect(policy.canAttemptNow(nowMs: 225_000) == false)

        policy.requestSoon(nowMs: 225_000)
        #expect(policy.canAttemptNow(nowMs: 225_000) == true)

        // Manual disconnect pause MUST remain intact even if `requestSoon` is called.
        policy.pauseForManualDisconnect(nowMs: 300_000)
        policy.requestSoon(nowMs: 305_000)
        #expect(policy.isPaused(nowMs: 305_000) == true)
        #expect(policy.canAttemptNow(nowMs: 305_000) == false)
        #expect(policy.canAttemptNow(nowMs: 600_000) == true)
    }

    @Test("coffeeAutoConnectFailurePolicyDistinguishesAuthFromConnectTimeoutAndSavedKeychainTimeout")
    func coffeeAutoConnectFailurePolicyDistinguishesAuthFromConnectTimeoutAndSavedKeychainTimeout() {
        // Machine powered off (connect timeout) MUST NEVER block auto-reconnect and uses fast 3s retry.
        let offSaved = CoffeeAutoConnectFailurePolicy.evaluate(failure: .connect, hasPendingNewPassword: false)
        #expect(offSaved.blocksAutoConnectForAuth == false)
        #expect(offSaved.retryKind == .connectTimeout)

        let offNewPwd = CoffeeAutoConnectFailurePolicy.evaluate(failure: .connect, hasPendingNewPassword: true)
        #expect(offNewPwd.blocksAutoConnectForAuth == false)
        #expect(offNewPwd.retryKind == .connectTimeout)

        // Genuine auth failure ALWAYS blocks auto-connect so wrong password is not hammered.
        let authSaved = CoffeeAutoConnectFailurePolicy.evaluate(failure: .auth, hasPendingNewPassword: false)
        #expect(authSaved.blocksAutoConnectForAuth == true)
        #expect(authSaved.retryKind == .standardBackoff)

        let authNew = CoffeeAutoConnectFailurePolicy.evaluate(failure: .auth, hasPendingNewPassword: true)
        #expect(authNew.blocksAutoConnectForAuth == true)
        #expect(authNew.retryKind == .standardBackoff)

        // Protocol timeout with a newly entered password indicates likely wrong password -> block & prompt.
        let protoNew = CoffeeAutoConnectFailurePolicy.evaluate(failure: .protocolTimeout, hasPendingNewPassword: true)
        #expect(protoNew.blocksAutoConnectForAuth == true)
        #expect(protoNew.retryKind == .standardBackoff)

        // Protocol timeout with an already-verified Keychain password -> transient radio/boot glitch, keep retrying.
        let protoSaved = CoffeeAutoConnectFailurePolicy.evaluate(failure: .protocolTimeout, hasPendingNewPassword: false)
        #expect(protoSaved.blocksAutoConnectForAuth == false)
        #expect(protoSaved.retryKind == .standardBackoff)

        // Other / nil failure -> never permanently blocks auto-connect.
        let other = CoffeeAutoConnectFailurePolicy.evaluate(failure: .other, hasPendingNewPassword: false)
        #expect(other.blocksAutoConnectForAuth == false)
        #expect(other.retryKind == .standardBackoff)

        let unknown = CoffeeAutoConnectFailurePolicy.evaluate(failure: nil, hasPendingNewPassword: false)
        #expect(unknown.blocksAutoConnectForAuth == false)
        #expect(unknown.retryKind == .standardBackoff)
    }
}
