import Foundation
import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
#if canImport(UIKit)
import UIKit
#endif
#if canImport(UserNotifications)
import UserNotifications
#endif

/// v0.11.0 Barista Presence, Acoustic Radar, Background Preheat Ready Notification,
/// OLED Dim Standby Brightness & Scale Cup-Drop Wake integration on `AppShellStore`.
///
/// All public-facing properties and methods consumed by Tasks 5 & 6 are exposed here so
/// UI views never need to touch `AppShellStore.swift`.
extension AppShellStore {
    // MARK: - Sandbox Lifecycle & Isolation (`live/` vs `mock-sandbox/`)

    func resetBaristaPresenceStateForSandboxSwitch() {
        preheatSlopePersistTask?.cancel()
        preheatSlopePersistTask = nil
        baristaPresencePreferencesStore = nil
        baristaPresenceSettings = BaristaPresenceSettings()
        preheatEtaEstimator = PreheatEtaEstimator()
        if preheatEtaSnapshot != .unavailable {
            preheatEtaSnapshot = .unavailable
        }
        lastNotifiedPreheatAlertCycleId = 0
        resetAcousticRadarTrackingState()
        lastAcousticCue = nil
        brewAcousticSynthPlayer.stop()
        preheatNotificationBridge.clearDeliveredPreheatNotification()
        disarmCupWake()
        screenBrightnessController.restoreIfNeeded()
    }

    func instantiateBaristaPresenceStores(sandbox targetSandbox: StorageSandbox) async {
        _ = targetSandbox
        baristaPresencePreferencesStore = BaristaPresencePreferencesStore(preferences: preferencesStore)
    }

    func reloadBaristaPresencePreferences() async {
        guard let store = baristaPresencePreferencesStore else { return }
        let loadedSettings = await store.loadSettings()
        let loadedSlopes = await store.loadSlopeProfile()
        guard baristaPresencePreferencesStore === store else { return }

        baristaPresenceSettings = loadedSettings
        preheatEtaEstimator = PreheatEtaEstimator(slopeProfile: loadedSlopes)
        if preheatEtaSnapshot != .unavailable {
            preheatEtaSnapshot = .unavailable
        }
        lastNotifiedPreheatAlertCycleId = 0
        await refreshPreheatNotificationStatus()
    }

    func resetPreheatEtaSessionState() {
        preheatEtaEstimator.reset()
        if preheatEtaSnapshot != .unavailable {
            preheatEtaSnapshot = .unavailable
        }
        resetAcousticRadarTrackingState()
        brewAcousticSynthPlayer.stop()
    }

    // MARK: - Scene Activity & Notification Permission Status

    /// Keeps `isAppForegroundActive` synchronized from `AdaptiveRootShell` / `HoyiAppMain`,
    /// clears delivered preheat notifications on return to foreground, and restores dimmed
    /// brightness immediately whenever leaving active foreground.
    func updateAppSceneActive(_ active: Bool) {
        let changed = (isAppForegroundActive != active)
        if changed {
            isAppForegroundActive = active
        }
        if active {
            preheatNotificationBridge.clearDeliveredPreheatNotification()
            if changed {
                Task { [weak self] in
                    await self?.refreshPreheatNotificationStatus()
                }
            }
        } else {
            screenBrightnessController.restoreIfNeeded()
            if changed {
                brewAcousticSynthPlayer.stop()
            }
        }
    }

    func refreshPreheatNotificationStatus() async {
        #if canImport(UserNotifications)
        let status = await preheatNotificationBridge.refreshAuthorizationStatus()
        let denied = (status == .denied)
        if preheatNotificationDenied != denied {
            preheatNotificationDenied = denied
        }
        #else
        if preheatNotificationDenied {
            preheatNotificationDenied = false
        }
        #endif
    }

    // MARK: - User Settings Actions (Device-Local, Outside 23-Group Backup)

    func updatePreheatSoakMinutes(_ minutes: Int) async {
        let sanitized = BaristaPresenceSettings.sanitizePreheatSoakMinutes(minutes)
        var next = baristaPresenceSettings
        guard next.preheatSoakMinutes != sanitized else { return }
        next.preheatSoakMinutes = sanitized
        await persistBaristaPresenceSettings(next)
        recomputePreheatEtaImmediately()
    }

    /// Updates preheat ready alert mode and lazily requests `UNUserNotificationCenter`
    /// authorization ONLY on explicit user switch to `.chime` or `.chimeVoice` when `.notDetermined`.
    func updatePreheatReadyAlertMode(_ mode: PreheatReadyAlertMode) async {
        var next = baristaPresenceSettings
        let modeChanged = (next.preheatReadyAlertMode != mode)
        if modeChanged {
            next.preheatReadyAlertMode = mode
            await persistBaristaPresenceSettings(next)
        }

        if mode == .chime || mode == .chimeVoice {
            _ = await preheatNotificationBridge.requestAuthorizationIfNotDetermined()
            await refreshPreheatNotificationStatus()
        } else {
            preheatNotificationBridge.clearDeliveredPreheatNotification()
            await refreshPreheatNotificationStatus()
        }
    }

    func skipPreheatSoak() {
        let nowMs = monotonicNowMsInternal()
        preheatEtaEstimator.skipSoak(nowMs: nowMs)
        lastNotifiedPreheatAlertCycleId = max(lastNotifiedPreheatAlertCycleId, preheatEtaEstimator.alertCycleId)
        recomputePreheatEtaImmediately(nowMs: nowMs)
    }

    /// Mutual-exclusion hook bound by `HoyiAppMain` so starting any acoustic preview
    /// (preheat alert or acoustic brew radar) immediately stops `BrewFeedbackAudioPlayer`.
    var onStopBrewFeedbackAudio: (() -> Void)? {
        get { brewAcousticSynthPlayer.onBeforePreviewStart }
        set { brewAcousticSynthPlayer.onBeforePreviewStart = newValue }
    }

    func previewPreheatReadyChime() {
        let targetC = effectiveBrewTargetC ?? latestSettings?.brewTemperatureC ?? activeCurveTemperatureC ?? 93
        let includeVoice = (baristaPresenceSettings.preheatReadyAlertMode == .chimeVoice)
        brewAcousticSynthPlayer.previewPreheatReady(
            temperatureText: "\(targetC)",
            language: language,
            includeVoice: includeVoice
        )
        emitPresenceHaptic(.softImpact)
    }

    func togglePreviewPreheatReadyChime() {
        let targetC = effectiveBrewTargetC ?? latestSettings?.brewTemperatureC ?? activeCurveTemperatureC ?? 93
        let includeVoice = (baristaPresenceSettings.preheatReadyAlertMode == .chimeVoice)
        brewAcousticSynthPlayer.togglePreviewPreheatReady(
            temperatureText: "\(targetC)",
            language: language,
            includeVoice: includeVoice
        )
        emitPresenceHaptic(.softImpact)
    }

    func togglePreviewBrewAcousticRadar() {
        brewAcousticSynthPlayer.togglePreviewAcousticRadar()
        emitPresenceHaptic(.softImpact)
    }

    func cycleBrewAcousticRadarMode() async {
        let next: BrewAcousticRadarMode
        switch baristaPresenceSettings.brewAcousticRadarMode {
        case .keyEvents:
            next = .full
        case .full:
            next = .off
        case .off:
            next = .keyEvents
        }
        await setBrewAcousticRadarMode(next)
    }

    func setBrewAcousticRadarMode(_ mode: BrewAcousticRadarMode) async {
        var next = baristaPresenceSettings
        guard next.brewAcousticRadarMode != mode else { return }
        next.brewAcousticRadarMode = mode
        await persistBaristaPresenceSettings(next)
        if mode == .off {
            brewAcousticSynthPlayer.stop()
        }
    }

    func updateBarStandbyDimAfterMinutes(_ minutes: Int) async {
        let sanitized = BaristaPresenceSettings.sanitizeBarStandbyDimAfterMinutes(minutes)
        var next = baristaPresenceSettings
        guard next.barStandbyDimAfterMinutes != sanitized else { return }
        next.barStandbyDimAfterMinutes = sanitized
        await persistBaristaPresenceSettings(next)
    }

    func updateBarStandbyCupWakeEnabled(_ enabled: Bool) async {
        var next = baristaPresenceSettings
        guard next.barStandbyCupWakeEnabled != enabled else { return }
        next.barStandbyCupWakeEnabled = enabled
        await persistBaristaPresenceSettings(next)
        if !enabled {
            disarmCupWake()
        }
    }

    func updateBarStandbyCupWakeDestination(_ dest: CupWakeDestination) async {
        var next = baristaPresenceSettings
        guard next.barStandbyCupWakeDestination != dest else { return }
        next.barStandbyCupWakeDestination = dest
        await persistBaristaPresenceSettings(next)
    }

    private func persistBaristaPresenceSettings(_ next: BaristaPresenceSettings) async {
        let sanitized = next.sanitized()
        let previous = baristaPresenceSettings
        baristaPresenceSettings = sanitized
        guard let store = baristaPresencePreferencesStore else { return }
        do {
            try await store.saveSettings(sanitized)
        } catch {
            baristaPresenceSettings = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    // MARK: - Preheat ETA Telemetry Observation & Single-Shot Foreground/Background Alert Dedup

    /// Feeds every `0x40` corrected brew boiler sample into `PreheatEtaEstimator`, persists
    /// learned 3-zone slopes per active sandbox, and enforces single-shot alert dedup across
    /// foreground chime vs background local notification (NEVER notifying in Mock or while brewing).
    func observePreheatEta(
        frame: HoyiMessage?,
        settings: CoffeeSettings?,
        frameAtMs: Int64?,
        nowMs: Int64,
        isExtracting: Bool
    ) {
        let correctedIdleHundredthsC: Int? = {
            guard let frame, case .idle(let idle) = frame else { return nil }
            if let frameAtMs, (nowMs - frameAtMs) > PreheatEtaEstimator.maxTelemetryGapMs {
                return nil
            }
            return BrewPreparation.correctedTemperature(
                rawHundredthsC: idle.brewTemperatureHundredthsC,
                compensationTenthsC: settings?.brewCompensationTenthsC ?? 0
            )
        }()

        let targetC = effectiveBrewTargetC ?? settings?.brewTemperatureC
        let heatingEnabled = settings?.brewHeating ?? false
        let nextSnapshot = preheatEtaEstimator.update(
            boilerTempHundredthsC: correctedIdleHundredthsC,
            targetTempC: targetC,
            heatingEnabled: heatingEnabled,
            coffeeReady: coffeeState == .ready,
            isAsleep: sleepRaw == 1,
            isShotActive: isExtracting,
            stability: boilerStabilityAssessment,
            soakMinutes: baristaPresenceSettings.preheatSoakMinutes,
            nowMs: nowMs
        )

        if preheatEtaSnapshot != nextSnapshot {
            preheatEtaSnapshot = nextSnapshot
        }

        if let updatedSlope = nextSnapshot.updatedSlopeProfile {
            schedulePersistPreheatSlopeProfile(updatedSlope)
        }

        if nextSnapshot.shouldFireReadyAlert,
           nextSnapshot.alertCycleId > 0,
           nextSnapshot.alertCycleId != lastNotifiedPreheatAlertCycleId {
            lastNotifiedPreheatAlertCycleId = nextSnapshot.alertCycleId
            dispatchPreheatReadyAlertIfEligible(snapshot: nextSnapshot, isExtracting: isExtracting)
        }
    }

    private func recomputePreheatEtaImmediately(nowMs: Int64? = nil) {
        observePreheatEta(
            frame: latestCoffeeFrame,
            settings: latestSettings,
            frameAtMs: latestCoffeeAtMs,
            nowMs: nowMs ?? monotonicNowMsInternal(),
            isExtracting: isShotActiveOrUnsettled || manualShotActive
        )
    }

    private func schedulePersistPreheatSlopeProfile(_ profile: PreheatSlopeProfile) {
        guard let store = baristaPresencePreferencesStore else { return }
        preheatSlopePersistTask?.cancel()
        preheatSlopePersistTask = Task { [weak self] in
            guard let self, self.baristaPresencePreferencesStore === store else { return }
            try? await store.saveSlopeProfile(profile)
        }
    }

    private func dispatchPreheatReadyAlertIfEligible(
        snapshot: PreheatEtaSnapshot,
        isExtracting: Bool
    ) {
        guard !isExtracting else { return }
        let alertMode = baristaPresenceSettings.preheatReadyAlertMode
        guard alertMode != .off else { return }

        let currentC: Double
        let targetC: Int
        let completedSoak: Bool
        if case .ready(let curr, let target, let soaked) = snapshot.phase {
            currentC = curr
            targetC = target
            completedSoak = soaked
        } else {
            return
        }

        if isAppForegroundActive {
            brewAcousticSynthPlayer.playPreheatReady(
                temperatureText: "\(targetC)",
                language: language,
                includeVoice: alertMode == .chimeVoice
            )
            emitPresenceHaptic(.success)
        } else {
            // Local notifications are strictly forbidden in Mock sandbox and while foreground active.
            guard runtimeMode == .live else { return }
            let tempText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), currentC)
            let lang = language
            Task { [weak self] in
                guard let self,
                      self.runtimeMode == .live,
                      !self.isAppForegroundActive else { return }
                await self.preheatNotificationBridge.postPreheatReadyNotification(
                    temperatureText: tempText,
                    completedSoak: completedSoak,
                    language: lang,
                    runtimeMode: self.runtimeMode,
                    isAppForegroundActive: self.isAppForegroundActive
                )
            }
        }
    }

    // MARK: - Brew Acoustic Radar Wiring (Single, Advanced 1-20 Hot-Switch, Passive Lever; Skips Sequences)

    func beginAcousticRadarForShot(
        shotId: String?,
        kind: BrewRadarShotKind,
        targetWeightHundredthsGram: Int?,
        startedAtMs: Int64
    ) {
        preheatNotificationBridge.clearDeliveredPreheatNotification()
        let normalizedTarget = (targetWeightHundredthsGram ?? 0) > 0 ? targetWeightHundredthsGram : nil
        let ghost: GhostShotTrack? = (kind == .pourOverSequence || !ghostReferenceEnabled)
            ? nil
            : activeGhostTrack

        brewAcousticRadarEngine.beginShot(
            kind: kind,
            targetWeightHundredthsGram: normalizedTarget,
            ghostTrack: ghost,
            startedAtMs: startedAtMs
        )
        brewAcousticRadarShotActive = true
        brewAcousticRadarActiveShotId = shotId
        brewAcousticRadarActiveKind = kind
        brewAcousticRadarConfiguredTargetWeightHg = normalizedTarget
        brewAcousticRadarLastHotSwitchStageIndex = activeHotSwitchStatus?.currentStageIndex ?? 0
        brewAcousticRadarLastHotSwitchTargetTenths = activeHotSwitchStatus?.currentStageTargetTenths
        brewAcousticRadarLastHotSwitchIsPressure = activeHotSwitchStatus?.currentStageAction.isPressure ?? false
    }

    func updateAcousticRadarActiveShotId(_ shotId: String?) {
        guard brewAcousticRadarShotActive else { return }
        brewAcousticRadarActiveShotId = shotId
    }

    func resolveAcousticRadarShotKind(curveItem: CurveLibraryItem?) -> BrewRadarShotKind {
        if activeShotSequenceDoc != nil
            || curveItem?.sequenceDocument != nil
            || (curveItem.map { CurveSequenceDocument.isSequenceId($0.id) } ?? false) {
            return .pourOverSequence
        }
        if curveItem?.customDocument?.isAdvancedMode == true
            || curveItem?.isAdvancedCurve == true
            || activeHotSwitchStatus != nil {
            return .advancedHotSwitch
        }
        return .singleCurve
    }

    func resolveAcousticRadarTargetWeightHundredthsGram(
        kind: BrewRadarShotKind,
        curveItem: CurveLibraryItem?
    ) -> Int? {
        switch kind {
        case .pourOverSequence, .passiveLever:
            return nil
        case .advancedHotSwitch:
            if let liveTarget = activeHotSwitchStatus?.effectiveFinalTargetWeightHundredthsGram,
               liveTarget > 0 {
                return liveTarget
            }
            if let custom = curveItem?.customDocument, let profile = custom.advancedProfile {
                let target = HotSwitchExecutionController.effectiveFinalTargetWeightHundredthsGram(
                    profile: profile,
                    overrideHundredthsGram: effectiveAdvancedFinalWeightOverrideHundredthsGram(for: custom)
                )
                return target > 0 ? target : nil
            }
            let fallback = effectiveActiveCurveTargetHundredthsGram
            return fallback > 0 ? fallback : nil
        case .singleCurve:
            let target = effectiveActiveCurveTargetHundredthsGram
            return target > 0 ? target : nil
        }
    }

    /// Observes `activeHotSwitchStatus` transitions (both Live & Mock) to emit `.stageSwitch` cues
    /// and arm the `2_500 ms` resistance suppression window on stage changes or target pressure drops.
    func observeHotSwitchStatusChangeForAcousticRadar(
        oldValue: HotSwitchExecutionController.LiveStatus?,
        newValue: HotSwitchExecutionController.LiveStatus?
    ) {
        guard let status = newValue, status.active else {
            return
        }

        // If Live advanced shot started before `snap.hotSwitchStatus` arrived, synchronize any
        // per-shot final target weight override before the first live point is recorded.
        if brewAcousticRadarShotActive,
           brewAcousticRadarActiveKind == .advancedHotSwitch,
           liveShotPoints.isEmpty,
           status.effectiveFinalTargetWeightHundredthsGram > 0,
           status.effectiveFinalTargetWeightHundredthsGram != brewAcousticRadarConfiguredTargetWeightHg {
            beginAcousticRadarForShot(
                shotId: brewAcousticRadarActiveShotId ?? activeShotId,
                kind: .advancedHotSwitch,
                targetWeightHundredthsGram: status.effectiveFinalTargetWeightHundredthsGram,
                startedAtMs: activeShotStartMonotonicMs ?? monotonicNowMsInternal()
            )
        }

        guard brewAcousticRadarShotActive, brewAcousticRadarActiveKind == .advancedHotSwitch else {
            return
        }

        let nowMs = monotonicNowMsInternal()
        var stageSwitched = false
        if status.currentStageIndex != brewAcousticRadarLastHotSwitchStageIndex {
            stageSwitched = true
            let cues = brewAcousticRadarEngine.noteStageSwitch(
                stageIndex: status.currentStageIndex,
                nowMs: nowMs,
                mode: baristaPresenceSettings.brewAcousticRadarMode
            )
            brewAcousticRadarLastHotSwitchStageIndex = status.currentStageIndex
            dispatchAcousticRadarCues(cues)
        }

        let currentIsPressure = status.currentStageAction.isPressure
        if currentIsPressure,
           brewAcousticRadarLastHotSwitchIsPressure,
           let prevTarget = brewAcousticRadarLastHotSwitchTargetTenths,
           status.currentStageTargetTenths < prevTarget {
            brewAcousticRadarEngine.notePressureTargetReduced(nowMs: nowMs)
        } else if !stageSwitched,
                  let oldStatus = oldValue,
                  oldStatus.active,
                  oldStatus.currentStageAction.isPressure,
                  !currentIsPressure {
            // Transitioning out of pressure control (e.g. into bloom/flow) also suppresses resistance spikes.
            brewAcousticRadarEngine.notePressureTargetReduced(nowMs: nowMs)
        }

        brewAcousticRadarLastHotSwitchTargetTenths = status.currentStageTargetTenths
        brewAcousticRadarLastHotSwitchIsPressure = currentIsPressure
    }

    func observeAcousticRadarSample(
        point: ShotPoint,
        nowMs: Int64,
        scaleConnected: Bool
    ) {
        guard brewAcousticRadarShotActive else { return }
        let mode = baristaPresenceSettings.brewAcousticRadarMode
        let beverageWeight = point.beverageHundredthsGram ?? point.weightHundredthsGram
        let cues = brewAcousticRadarEngine.observeSample(
            mode: mode,
            elapsedMs: point.elapsedMs,
            nowMs: nowMs,
            pressureTenthsBar: point.pressureTenthsBar,
            waterFlowTenthsMlPerSec: point.machineFlowTenthsMlPerSecond,
            scaleFlowHundredthsGPerSec: point.scaleFlowHundredths,
            beverageWeightHundredthsGram: beverageWeight,
            scaleConnected: scaleConnected
        )
        dispatchAcousticRadarCues(cues)
    }

    func finishAcousticRadarForShot(
        status: ShotStatus,
        reason: String?,
        isPassiveShot: Bool
    ) {
        guard brewAcousticRadarShotActive else { return }
        let parsedStopReason = reason.flatMap(StopReason.init(rawValue:))
        let isExplicitManualStop = (parsedStopReason == .manual)
            || (reason == strings("extraction_stop_manual"))
            || (reason == "手动停止")
            || (reason == "Manual stop")
        let isAbortStop = (parsedStopReason == .scaleUnavailable)
            || (parsedStopReason == .tareUnconfirmed)
            || (parsedStopReason == .startConditionsChanged)
            || (reason == "alarm")
        let completedNaturally = (status == .ended)
            && !hasBlockingAlarm
            && !isAbortStop
            && (isPassiveShot || !isExplicitManualStop)

        // Yield `.shotComplete` whenever existing `brewFeedbackEnabled` voice encouragement is on.
        let cues = brewAcousticRadarEngine.finishShot(
            mode: baristaPresenceSettings.brewAcousticRadarMode,
            completedNaturally: completedNaturally,
            voiceEncouragementEnabled: brewFeedbackEnabled
        )
        resetAcousticRadarTrackingState()
        dispatchAcousticRadarCues(cues)
    }

    func resetAcousticRadarTrackingState() {
        brewAcousticRadarEngine = BrewAcousticRadarEngine()
        brewAcousticRadarShotActive = false
        brewAcousticRadarActiveShotId = nil
        brewAcousticRadarActiveKind = nil
        brewAcousticRadarConfiguredTargetWeightHg = nil
        brewAcousticRadarLastHotSwitchStageIndex = 0
        brewAcousticRadarLastHotSwitchTargetTenths = nil
        brewAcousticRadarLastHotSwitchIsPressure = false
    }

    private func dispatchAcousticRadarCues(_ cues: [BrewAcousticCue]) {
        guard !cues.isEmpty else { return }
        lastAcousticCue = cues.last
        acousticPulseNonce &+= 1
        brewAcousticSynthPlayer.play(cues: cues)

        for cue in cues {
            switch cue {
            case .firstDrop:
                emitPresenceHaptic(.softImpact)
            case .stageSwitch:
                emitPresenceHaptic(.selection)
            case .channelingWarning:
                emitPresenceHaptic(.warning)
            case .finalCountdown3g, .finalCountdown2g, .finalCountdown1g:
                emitPresenceHaptic(.lightImpact)
            case .shotComplete:
                emitPresenceHaptic(.success)
            }
        }
    }

    // MARK: - Bar Standby Bluetooth Scale Cup-Drop Wake

    func armCupWake() {
        armCupWake(atMs: monotonicNowMsInternal())
    }

    func armCupWake(atMs: Int64) {
        lastCupWakeSampleReceivedAtMs = nil
        cupWakeTriggerEvent = nil
        guard baristaPresenceSettings.barStandbyCupWakeEnabled else {
            cupWakeDetector.disarm()
            return
        }
        cupWakeDetector.arm(atMs: atMs)
    }

    func disarmCupWake() {
        cupWakeDetector.disarm()
        lastCupWakeSampleReceivedAtMs = nil
        cupWakeTriggerEvent = nil
    }

    @discardableResult
    func evaluateBarStandbyCupWake(weightHundredthsGram: Int, atMs: Int64) -> CupWakeEvent {
        guard baristaPresenceSettings.barStandbyCupWakeEnabled,
              cupWakeDetector.isArmed else {
            return .none
        }
        let event = cupWakeDetector.observeScaleSample(
            weightHundredthsGram: weightHundredthsGram,
            atMs: atMs
        )
        if case .cupPlaced = event {
            cupWakeTriggerEvent = event
            cupWakeTriggerNonce &+= 1
            playCupWakeFeedback()
        }
        return event
    }

    /// Feeds fresh 10Hz Bluetooth scale samples into `cupWakeDetector` whenever armed by
    /// `BarStandbyDashboardView`, deduplicating identical `receivedAtMs` frames and re-arming
    /// cleanly if the scale disconnects mid-standby.
    func observeScaleSampleForCupWakeIfArmed(
        observation: ScaleObservation?,
        scaleReady: Bool,
        nowMs: Int64
    ) {
        guard baristaPresenceSettings.barStandbyCupWakeEnabled,
              cupWakeDetector.isArmed else {
            return
        }
        guard scaleReady,
              let obs = observation,
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: obs.hundredthsGram,
                  atMs: obs.receivedAtMs,
                  nowMs: nowMs
              ) else {
            if cupWakeDetector.lockedBaselineHundredthsGram != nil || lastCupWakeSampleReceivedAtMs != nil {
                cupWakeDetector.arm(atMs: nowMs)
                lastCupWakeSampleReceivedAtMs = nil
            }
            return
        }
        guard lastCupWakeSampleReceivedAtMs != obs.receivedAtMs else { return }
        lastCupWakeSampleReceivedAtMs = obs.receivedAtMs
        _ = evaluateBarStandbyCupWake(
            weightHundredthsGram: obs.hundredthsGram,
            atMs: obs.receivedAtMs
        )
    }

    func playCupWakeFeedback() {
        brewAcousticSynthPlayer.play(.cupWake)
        emitPresenceHaptic(.softImpact)
    }

    // MARK: - Unified Save & Optional Activate for Advanced + Traditional Curve Editors (Task 6)

    @discardableResult
    func selectAndSaveCustomCurve(
        _ doc: CustomCurveDocument,
        expected: CustomCurveDocument? = nil,
        activateAfterSave: Bool
    ) async throws -> CustomCurveDocument {
        guard !doc.isBuiltInPreset && !AdvancedCurveProfile.isPresetId(doc.id) else {
            throw CustomCurveStoreError.invalidDocument("Built-in advanced presets are read-only")
        }
        try doc.validate()
        try await saveCustomCurve(doc, expected: expected)
        notifyCloudDriveLocalChange(reason: doc.isAdvancedMode ? "advanced_curve_saved" : "custom_curve_saved")
        if activateAfterSave {
            await selectCurve(id: doc.id)
        }
        return customCurves.first(where: { $0.id == doc.id }) ?? doc
    }

    // MARK: - Non-Blocking Local Haptic Dispatch

    private enum PresenceHapticStyle {
        case selection
        case lightImpact
        case softImpact
        case success
        case warning
    }

    private func emitPresenceHaptic(_ style: PresenceHapticStyle) {
        #if canImport(UIKit)
        guard HoyiHapticsPreference.isEnabled else { return }
        switch style {
        case .selection:
            let generator = UISelectionFeedbackGenerator()
            generator.selectionChanged()
        case .lightImpact:
            let generator = UIImpactFeedbackGenerator(style: .light)
            generator.impactOccurred(intensity: 0.65)
        case .softImpact:
            let generator = UIImpactFeedbackGenerator(style: .soft)
            generator.impactOccurred(intensity: 0.72)
        case .success:
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.success)
        case .warning:
            let generator = UINotificationFeedbackGenerator()
            generator.notificationOccurred(.warning)
        }
        #else
        _ = style
        #endif
    }
}
