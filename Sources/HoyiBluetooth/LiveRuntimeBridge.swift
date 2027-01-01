import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

/// High-frequency `0x80` extraction sample captured directly on `@HoyiSessionActor` so
/// 10Hz real-machine telemetry is never decimated by UI polling cadence.
public struct BufferedExtractionSample: Equatable, Sendable {
    public let seq: UInt64
    public let receivedAtMs: Int64
    public let frame: ExtractionTelemetry
    public let scaleObservation: ScaleObservation?
    public let brewCompensationTenthsC: Int
    public let scaleReady: Bool
    public let scaleEpoch: Int64
    public let confirmedBeverageHundredthsGram: Int?

    public init(
        seq: UInt64,
        receivedAtMs: Int64,
        frame: ExtractionTelemetry,
        scaleObservation: ScaleObservation?,
        brewCompensationTenthsC: Int,
        scaleReady: Bool = false,
        scaleEpoch: Int64 = 0,
        confirmedBeverageHundredthsGram: Int? = nil
    ) {
        self.seq = seq
        self.receivedAtMs = receivedAtMs
        self.frame = frame
        self.scaleObservation = scaleObservation
        self.brewCompensationTenthsC = brewCompensationTenthsC
        self.scaleReady = scaleReady
        self.scaleEpoch = scaleEpoch
        self.confirmedBeverageHundredthsGram = confirmedBeverageHundredthsGram
    }
}

/// Immutable `Sendable` telemetry & recovery snapshot projected from `@HoyiSessionActor`
/// back to `@MainActor AppShellStore`.
///
/// Separates normal in-flight writes/preheat/extractions from genuine `UNKNOWN` recovery states
/// (tracker `.unknown`, `brewPreparation.state == .unknown`, `extractionController.state == .outcomeUnknown`,
/// or orphaned persisted recovery records restored from disk on startup).
public struct LiveRuntimeSnapshot: Sendable {
    public let nowMs: Int64
    public let coffeeState: DeviceState
    public let coffeeAddress: String?
    public let coffeeLastFailure: CoffeeSessionFailure?
    public let scaleState: DeviceState
    public let scaleAddress: String?
    public let scaleProtocolId: String?
    public let scaleCapabilities: ScaleCapabilities?
    public let scaleObservation: ScaleObservation?
    public let coffeeFrame: HoyiMessage?
    public let coffeeAtMs: Int64?
    public let alarmBits: UInt16?
    public let alarmAtMs: Int64?
    public let settings: CoffeeSettings?
    public let settingsAtMs: Int64?
    public let sleepSchedule: WeeklySleepSchedule?
    public let sleepRaw: Int?
    public let correctedTempHundredthsC: Int?
    public let shotState: ExtractionState
    public let brewPreparationState: BrewPreparation.State
    public let preheatTargetC: Int?
    public let downlinkUnresponsive: Bool
    public let startUnresponsive: Bool
    public let reconnectedNotice: Bool
    /// Non-nil ONLY for genuine `UNKNOWN` write recovery or a disk-restored orphaned record.
    public let unknownWriteKind: MachineWriteRecoveryState.Kind?
    /// True ONLY for genuine `.outcomeUnknown` or a disk-restored orphaned shot recovery record.
    public let shotRecoveryUnknown: Bool
    /// True ONLY for genuine preheat `.unknown` or a disk-restored orphaned `brewWait` record.
    public let preheatRecoveryUnknown: Bool
    public let tareStatus: StandaloneTare.State
    public let machineWritePendingBusy: Bool
    public let canResyncUnknownWrite: Bool
    public let lastStopReason: StopReason?
    public let lastMessage: String?
    public let lastMessageSeq: UInt64
    /// Non-nil while a multi-stage `CurveSequenceDocument` run is active (`.pouring`, `.resting`, `.stopping`).
    public let sequenceStatus: SequenceExecutionController.LiveStatus?
    /// Terminal reason from the most recent sequence run (cleared on next start or manual acknowledgement).
    public let sequenceTerminalReason: String?
    /// Non-nil while a Schema 4 / `adv-preset-*` hot-switch advanced curve run is active (or holding
    /// `.outcomeUnknown` until recovery acknowledgement). Read-only UI projection; NEVER sets `machineWritePendingBusy`.
    public let hotSwitchStatus: HotSwitchExecutionController.LiveStatus?
    /// Effective in-place brew boiler target (coalesced queued/in-flight step or observed `0x83`).
    public let effectiveBrewTargetC: Int?
    /// Effective in-place steam boiler target (coalesced queued/in-flight step or observed `0x83`).
    public let effectiveSteamTargetC: Int?
    /// Monotonic timestamp of the most recent `0x01` readback gap while awake idle (cleared on fresh `0x40`/`0x41`).
    public let settingsReadbackGapAtMs: Int64?
    /// True while a start request is waiting for the next fresh `0x40` frame after a `0x01` readback gap.
    public let pendingIdleFreshStartActive: Bool
    /// Monotonic sequence number of the latest buffered `0x80` extraction sample.
    public let latestExtractionSampleSeq: UInt64
    /// True while `PassiveShotDetector` observes an active machine-initiated physical lever shot (left or right).
    public let manualShotActive: Bool
    /// True ONLY when the active passive shot is a right-lever automatic recipe (`slot == 9`).
    public let rightLeverAutoActive: Bool
    /// True when the current unconfirmed machine write reminder can be dismissed offline with 0 BLE writes.
    public let canDismissUnconfirmedWriteReminder: Bool
    /// Latest left-lever manual opening percentage (`0...100%`) extracted from `0x80` `slot 6/7` active frames.
    public let latestLeverOpeningPercent: Int?
    /// Raw unfiltered unconfirmed-write / in-flight state for conservative remote control (e.g. Open MCP sleep).
    /// NEVER reuses `#371` UI-silenced `unknownWriteKind`.
    public let hasRawUnconfirmedMachineWriteForRemoteControl: Bool
    /// True while a sleep command write or readback confirmation is actively in progress.
    public let sleepWriteInProgress: Bool
    /// Monotonic display/recording scale coordinate epoch (incremented on scale switch, disconnect/reconnect, or tare).
    public let scaleEpoch: Int64
    /// Read-only confirmed net beverage weight (`>= 0`, hundredths of a gram) above an active confirmed tare baseline.
    /// Display/recording only; never grants pump-stop, tare, or extraction-start authority.
    public let confirmedBeverageHundredthsGram: Int?
    /// Completed read-only post-stop drip observation (strictly non-blocking; decoupled from shot/write busy flags).
    public let completedPostStopDripObservation: PostStopDripObservation?
    /// Combined terminal post-stop drip resolution (includes settled final cup weight even when lag learning rejects).
    public let completedPostStopDripResolution: PostStopDripResolution?
    /// True while the read-only, non-blocking 3.5-second post-stop drip observer is actively sampling the scale.
    public let isPostStopDripObserving: Bool
    /// Monotonic sequence number incremented each time a read-only post-stop drip observation finishes.
    public let completedPostStopDripSeq: UInt64

    public init(
        nowMs: Int64,
        coffeeState: DeviceState,
        coffeeAddress: String?,
        coffeeLastFailure: CoffeeSessionFailure? = nil,
        scaleState: DeviceState,
        scaleAddress: String?,
        scaleProtocolId: String?,
        scaleCapabilities: ScaleCapabilities?,
        scaleObservation: ScaleObservation?,
        coffeeFrame: HoyiMessage?,
        coffeeAtMs: Int64?,
        alarmBits: UInt16?,
        alarmAtMs: Int64?,
        settings: CoffeeSettings?,
        settingsAtMs: Int64?,
        sleepSchedule: WeeklySleepSchedule?,
        sleepRaw: Int?,
        correctedTempHundredthsC: Int?,
        shotState: ExtractionState,
        brewPreparationState: BrewPreparation.State,
        preheatTargetC: Int?,
        downlinkUnresponsive: Bool,
        startUnresponsive: Bool,
        reconnectedNotice: Bool,
        unknownWriteKind: MachineWriteRecoveryState.Kind?,
        shotRecoveryUnknown: Bool,
        preheatRecoveryUnknown: Bool,
        tareStatus: StandaloneTare.State,
        machineWritePendingBusy: Bool = false,
        canResyncUnknownWrite: Bool = false,
        lastStopReason: StopReason?,
        lastMessage: String?,
        lastMessageSeq: UInt64 = 0,
        sequenceStatus: SequenceExecutionController.LiveStatus? = nil,
        sequenceTerminalReason: String? = nil,
        hotSwitchStatus: HotSwitchExecutionController.LiveStatus? = nil,
        effectiveBrewTargetC: Int? = nil,
        effectiveSteamTargetC: Int? = nil,
        settingsReadbackGapAtMs: Int64? = nil,
        pendingIdleFreshStartActive: Bool = false,
        latestExtractionSampleSeq: UInt64 = 0,
        manualShotActive: Bool = false,
        rightLeverAutoActive: Bool = false,
        canDismissUnconfirmedWriteReminder: Bool = false,
        latestLeverOpeningPercent: Int? = nil,
        hasRawUnconfirmedMachineWriteForRemoteControl: Bool = false,
        sleepWriteInProgress: Bool = false,
        scaleEpoch: Int64 = 0,
        confirmedBeverageHundredthsGram: Int? = nil,
        completedPostStopDripObservation: PostStopDripObservation? = nil,
        completedPostStopDripResolution: PostStopDripResolution? = nil,
        isPostStopDripObserving: Bool = false,
        completedPostStopDripSeq: UInt64 = 0
    ) {
        self.nowMs = nowMs
        self.coffeeState = coffeeState
        self.coffeeAddress = coffeeAddress
        self.coffeeLastFailure = coffeeLastFailure
        self.scaleState = scaleState
        self.scaleAddress = scaleAddress
        self.scaleProtocolId = scaleProtocolId
        self.scaleCapabilities = scaleCapabilities
        self.scaleObservation = scaleObservation
        self.coffeeFrame = coffeeFrame
        self.coffeeAtMs = coffeeAtMs
        self.alarmBits = alarmBits
        self.alarmAtMs = alarmAtMs
        self.settings = settings
        self.settingsAtMs = settingsAtMs
        self.sleepSchedule = sleepSchedule
        self.sleepRaw = sleepRaw
        self.correctedTempHundredthsC = correctedTempHundredthsC
        self.shotState = shotState
        self.brewPreparationState = brewPreparationState
        self.preheatTargetC = preheatTargetC
        self.downlinkUnresponsive = downlinkUnresponsive
        self.startUnresponsive = startUnresponsive
        self.reconnectedNotice = reconnectedNotice
        self.unknownWriteKind = unknownWriteKind
        self.shotRecoveryUnknown = shotRecoveryUnknown
        self.preheatRecoveryUnknown = preheatRecoveryUnknown
        self.tareStatus = tareStatus
        self.machineWritePendingBusy = machineWritePendingBusy
        self.canResyncUnknownWrite = canResyncUnknownWrite
        self.lastStopReason = lastStopReason
        self.lastMessage = lastMessage
        self.lastMessageSeq = lastMessageSeq
        self.sequenceStatus = sequenceStatus
        self.sequenceTerminalReason = sequenceTerminalReason
        self.hotSwitchStatus = hotSwitchStatus
        self.effectiveBrewTargetC = effectiveBrewTargetC
        self.effectiveSteamTargetC = effectiveSteamTargetC
        self.settingsReadbackGapAtMs = settingsReadbackGapAtMs
        self.pendingIdleFreshStartActive = pendingIdleFreshStartActive
        self.latestExtractionSampleSeq = latestExtractionSampleSeq
        self.manualShotActive = manualShotActive
        self.rightLeverAutoActive = rightLeverAutoActive
        self.canDismissUnconfirmedWriteReminder = canDismissUnconfirmedWriteReminder
        self.latestLeverOpeningPercent = latestLeverOpeningPercent
        self.hasRawUnconfirmedMachineWriteForRemoteControl = hasRawUnconfirmedMachineWriteForRemoteControl
        self.sleepWriteInProgress = sleepWriteInProgress
        self.scaleEpoch = scaleEpoch
        self.confirmedBeverageHundredthsGram = confirmedBeverageHundredthsGram
        self.completedPostStopDripObservation = completedPostStopDripObservation
        self.completedPostStopDripResolution = completedPostStopDripResolution
        self.isPostStopDripObserving = isPostStopDripObserving
        self.completedPostStopDripSeq = completedPostStopDripSeq
    }
}

/// Raw unfiltered 12-gate safety snapshot projected 1:1 with `LiveRuntimeBridge.canAcceptRemoteSleepCommand()`.
///
/// Explicitly folds `boilerTargetSteps.active || autoRefreshInFlight` into `anyControlWriteInFlight`,
/// `pendingIdleFreshStart != nil` into `extractionActive`, and `downlinkRecovery.snapshot.isControlUnresponsive`
/// into `downlinkUnresponsive` so 12-gate remote error codes and actual sleep acceptance can NEVER diverge.
public struct LiveRuntimeRemoteSleepGateSnapshot: Equatable, Sendable {
    public let nowMonotonicMs: Int64
    public let serviceAvailable: Bool
    public let coffeeState: DeviceState
    public let downlinkUnresponsive: Bool
    public let observedFirmware: CoffeeFirmware?
    public let firmwareSupported: Bool
    public let hasIdleTelemetry: Bool
    public let lastIdleAtMs: Int64?
    public let idleTelemetryFresh: Bool
    public let lastCoffeeFrame: HoyiMessage?
    public let lastCoffeeAtMs: Int64?
    public let sleepStateRaw: Int?
    public let alarmBits: UInt16?
    public let blockingAlarm: Bool
    public let shotState: ExtractionState
    public let sequenceActive: Bool
    public let manualShotActive: Bool
    public let pendingIdleFreshStartActive: Bool
    public let extractionActive: Bool
    public let brewPreparationState: BrewPreparation.State
    public let sleepWriteInProgress: Bool
    public let anyControlWriteInFlight: Bool
    public let machineWriteRecoveryPending: Bool
    public let restoredMachineWriteOrphan: Bool
    public let shotRecoveryPending: Bool
    public let restoredShotRecoveryOrphan: Bool
    public let manualSafetyActive: Bool
    public let anyWriteTrackerUnknown: Bool
    public let hasRawUnconfirmedMachineWrite: Bool
    public let scaleState: DeviceState
    public let scaleTareState: StandaloneTare.State
    public let scaleTareInFlight: Bool
    public let scalePreflightActive: Bool
    public let sequenceScaleModeActive: Bool

    public var canAcceptRemoteSleep: Bool {
        serviceAvailable
            && coffeeState == .ready
            && !downlinkUnresponsive
            && firmwareSupported
            && hasIdleTelemetry
            && idleTelemetryFresh
            && sleepStateRaw == 0
            && !blockingAlarm
            && !extractionActive
            && !manualShotActive
            && !scalePreflightActive
            && brewPreparationState == .idle
            && !sleepWriteInProgress
            && !anyControlWriteInFlight
            && !hasRawUnconfirmedMachineWrite
    }

    public init(
        nowMonotonicMs: Int64,
        serviceAvailable: Bool,
        coffeeState: DeviceState,
        downlinkUnresponsive: Bool,
        observedFirmware: CoffeeFirmware?,
        firmwareSupported: Bool,
        hasIdleTelemetry: Bool,
        lastIdleAtMs: Int64?,
        idleTelemetryFresh: Bool,
        lastCoffeeFrame: HoyiMessage?,
        lastCoffeeAtMs: Int64?,
        sleepStateRaw: Int?,
        alarmBits: UInt16?,
        blockingAlarm: Bool,
        shotState: ExtractionState,
        sequenceActive: Bool,
        manualShotActive: Bool,
        pendingIdleFreshStartActive: Bool,
        extractionActive: Bool,
        brewPreparationState: BrewPreparation.State,
        sleepWriteInProgress: Bool,
        anyControlWriteInFlight: Bool,
        machineWriteRecoveryPending: Bool,
        restoredMachineWriteOrphan: Bool,
        shotRecoveryPending: Bool,
        restoredShotRecoveryOrphan: Bool,
        manualSafetyActive: Bool,
        anyWriteTrackerUnknown: Bool,
        hasRawUnconfirmedMachineWrite: Bool,
        scaleState: DeviceState,
        scaleTareState: StandaloneTare.State,
        scaleTareInFlight: Bool,
        scalePreflightActive: Bool = false,
        sequenceScaleModeActive: Bool = false
    ) {
        self.nowMonotonicMs = nowMonotonicMs
        self.serviceAvailable = serviceAvailable
        self.coffeeState = coffeeState
        self.downlinkUnresponsive = downlinkUnresponsive
        self.observedFirmware = observedFirmware
        self.firmwareSupported = firmwareSupported
        self.hasIdleTelemetry = hasIdleTelemetry
        self.lastIdleAtMs = lastIdleAtMs
        self.idleTelemetryFresh = idleTelemetryFresh
        self.lastCoffeeFrame = lastCoffeeFrame
        self.lastCoffeeAtMs = lastCoffeeAtMs
        self.sleepStateRaw = sleepStateRaw
        self.alarmBits = alarmBits
        self.blockingAlarm = blockingAlarm
        self.shotState = shotState
        self.sequenceActive = sequenceActive
        self.manualShotActive = manualShotActive
        self.pendingIdleFreshStartActive = pendingIdleFreshStartActive
        self.extractionActive = extractionActive
        self.brewPreparationState = brewPreparationState
        self.sleepWriteInProgress = sleepWriteInProgress
        self.anyControlWriteInFlight = anyControlWriteInFlight
        self.machineWriteRecoveryPending = machineWriteRecoveryPending
        self.restoredMachineWriteOrphan = restoredMachineWriteOrphan
        self.shotRecoveryPending = shotRecoveryPending
        self.restoredShotRecoveryOrphan = restoredShotRecoveryOrphan
        self.manualSafetyActive = manualSafetyActive
        self.anyWriteTrackerUnknown = anyWriteTrackerUnknown
        self.hasRawUnconfirmedMachineWrite = hasRawUnconfirmedMachineWrite
        self.scaleState = scaleState
        self.scaleTareState = scaleTareState
        self.scaleTareInFlight = scaleTareInFlight
        self.scalePreflightActive = scalePreflightActive
        self.sequenceScaleModeActive = sequenceScaleModeActive
    }
}

/// Thread-safe permit box for initial coffee `0x01` synchronization retry when only `0x40` idle arrives.
private final class SyncRefreshPermitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var allowed: Bool = true

    func setAllowed(_ value: Bool) {
        lock.withLock { allowed = value }
    }

    func isAllowed() -> Bool {
        lock.withLock { allowed }
    }
}

/// Thread-safe start-permit snapshot bridging async `CurveLibrary` verification on `@MainActor`
/// into synchronous `DeviceSession` permit callbacks on `@HoyiSessionActor`.
///
/// While a sequence is active, ONLY that sequence's planned parameters (plus bounded step-down
/// cooling adjustments) are permitted — unrelated single-curve permits never apply.
private final class StartPermitBox: @unchecked Sendable {
    private let lock = NSLock()
    private var activeSequenceId: String?
    private var activeSequenceRuns: [CurveSequenceDocument.PlannedRun] = []
    private var activeSequenceInitialTempC: Int?
    private var activeAdvancedCurveId: String?
    private var activeAdvancedProfile: AdvancedCurveProfile?
    private var activeAdvancedTemperatureC: Int?
    private var authorizedSingleCurveId: String?
    private var authorizedPressureParams: Set<StartParameters> = []
    private var authorizedCurveParams: Set<StartParameters> = []

    func setAuthorizedSingleCurve(
        curveId: String?,
        pressureParameters: Set<StartParameters>,
        curveParameters: Set<StartParameters>
    ) {
        lock.withLock {
            authorizedSingleCurveId = curveId
            authorizedPressureParams = pressureParameters
            authorizedCurveParams = curveParameters
        }
    }

    func setActiveSequence(documentId: String, runs: [CurveSequenceDocument.PlannedRun]) {
        lock.withLock {
            activeSequenceId = documentId
            activeSequenceRuns = runs
            activeSequenceInitialTempC = runs.first?.desiredTemperatureC
        }
    }

    func clearActiveSequence() {
        lock.withLock {
            activeSequenceId = nil
            activeSequenceRuns = []
            activeSequenceInitialTempC = nil
        }
    }

    func setActiveAdvancedCurve(
        curveId: String,
        temperatureC: Int,
        profile: AdvancedCurveProfile
    ) {
        lock.withLock {
            activeAdvancedCurveId = curveId
            activeAdvancedTemperatureC = temperatureC
            activeAdvancedProfile = profile
        }
    }

    func clearActiveAdvancedCurve() {
        lock.withLock {
            activeAdvancedCurveId = nil
            activeAdvancedTemperatureC = nil
            activeAdvancedProfile = nil
        }
    }

    func clearAll() {
        lock.withLock {
            activeSequenceId = nil
            activeSequenceRuns = []
            activeSequenceInitialTempC = nil
            activeAdvancedCurveId = nil
            activeAdvancedTemperatureC = nil
            activeAdvancedProfile = nil
            authorizedSingleCurveId = nil
            authorizedPressureParams = []
            authorizedCurveParams = []
        }
    }

    private func sequencePermitsLocked(_ parameters: StartParameters) -> Bool {
        guard parameters.slot == 7, let initialTemp = activeSequenceInitialTempC else { return false }
        return activeSequenceRuns.contains { run in
            if run.parameters == parameters { return true }
            guard run.desiredTemperatureC < initialTemp,
                  (run.desiredTemperatureC...(initialTemp + 2)).contains(parameters.temperatureC) else {
                return false
            }
            var adjusted = run.parameters
            adjusted.temperatureC = parameters.temperatureC
            return adjusted == parameters
        }
    }

    private func advancedPermitsLocked(_ parameters: StartParameters) -> Bool {
        guard let profile = activeAdvancedProfile,
              let temperatureC = activeAdvancedTemperatureC else {
            return false
        }
        return profile.permitsHotSwitchParameters(temperatureC: temperatureC, parameters: parameters)
    }

    func permitsPressure(_ parameters: StartParameters, external: (StartParameters) -> Bool) -> Bool {
        lock.withLock {
            if activeSequenceId != nil {
                return sequencePermitsLocked(parameters)
            }
            if activeAdvancedCurveId != nil {
                return advancedPermitsLocked(parameters)
            }
            return authorizedPressureParams.contains(parameters) || external(parameters)
        }
    }

    func permitsCurve(_ parameters: StartParameters, external: (StartParameters) -> Bool) -> Bool {
        lock.withLock {
            if activeSequenceId != nil {
                return sequencePermitsLocked(parameters)
            }
            if activeAdvancedCurveId != nil {
                return advancedPermitsLocked(parameters)
            }
            return authorizedCurveParams.contains(parameters) || external(parameters)
        }
    }
}

/// Owns the live BLE runtime on `@HoyiSessionActor`:
/// - `DeviceSession` (coffee + scale) paired with `MonotonicGattDriverBridge`
/// - Reusable `CentralManagerCoordinator` (never permanently closed by `shutdown()`)
/// - `CoffeeSessionControl`, `ScaleSessionControl`, and `ExtractionController`
/// - Two-phase durable recovery barriers under `<sandbox>/live/recovery/`
/// - `BrewPreparation`, `CoffeeDownlinkRecovery`, `MachineWriteWatchdog`, and all 4 write trackers
///
/// Only immutable `Sendable` snapshots cross back to `@MainActor`.
@HoyiSessionActor
public final class LiveRuntimeBridge {
    public typealias CoffeeDriverFactory = @Sendable (CoreBluetoothGattEvents) -> any GattTransportDriver
    public typealias ScaleDriverFactory = @Sendable (any ScaleProtocolAdapter, CoreBluetoothGattEvents) -> any GattTransportDriver

    private struct WatchdogDeadline {
        let dueAtMs: Int64
        let fire: () -> Void
    }

    private let clock: @Sendable () -> Int64
    private let wallClock: @Sendable () -> WallClockDateTime
    private let backend: any BLECentralBackend
    private let traceStore: TraceStore?
    private let allowedStartFrames: Set<String>
    private let externalCustomPressureStartPermit: @Sendable (StartParameters) -> Bool
    private let externalCustomCurveStartPermit: @Sendable (StartParameters) -> Bool
    private let startPermitBox = StartPermitBox()
    private let syncRefreshPermitBox = SyncRefreshPermitBox()
    private let coffeeDriverFactory: CoffeeDriverFactory
    private let scaleDriverFactory: ScaleDriverFactory
    public nonisolated let coordinator: CentralManagerCoordinator

    // Two-phase durable persistence barriers under `live/recovery/`
    private let shotBarrier: RecoveryPersistenceBarrier<ShotRecoveryState.Record>
    private let machineWriteBarrier: RecoveryPersistenceBarrier<MachineWriteRecoveryState.Record>
    private let tareBarrier: TarePersistenceBarrier

    private let shotRecovery: ShotRecoveryState
    private let machineWriteRecovery: MachineWriteRecoveryState
    private let standaloneTare: StandaloneTare

    // Write & recovery state machines
    private let settingsTracker = SettingsWriteTracker()
    private let cupResetTracker = CupResetTracker()
    private let sleepNowTracker = SleepNowTracker()
    private let sleepScheduleTracker = SleepScheduleWriteTracker()
    private let brewPreparation = BrewPreparation()
    private let downlinkRecovery = CoffeeDownlinkRecovery()
    private let passiveShot = PassiveShotDetector()
    private let passiveScaleTare = PassiveScaleTareController()
    private var watchdogDeadlines: [WatchdogDeadline] = []
    private var writeWatchdog: MachineWriteWatchdog!

    // Active-vs-orphan recovery ownership tracking
    private var restoredShotRecoveryOrphan: Bool
    private var restoredMachineWriteOrphan: Bool
    private var brewRecoveryClearFailed: Bool = false
    private var activeShotOwnedByController: Bool = false
    private var activeShotRecoveryOwner: RecoveryOwnership?
    private var activeShotAddress: String?
    private var activeSettingRecoveryOwner: RecoveryOwnership?
    private var activeCupResetRecoveryOwner: RecoveryOwnership?
    private var activeCupResetToken: UInt64?
    private var activeSleepScheduleRecoveryOwner: RecoveryOwnership?
    private var activeSleepNowRecoveryOwner: RecoveryOwnership?
    private var lastObservedStartSentAtMs: Int64?

    // Passive physical-lever shot & Studio preheat handoff tracking (#370/#367/#379)
    private var passiveCommitted: Bool = false
    private var passiveArmedRecovery: Bool = false
    private var passiveMayClearRecovery: Bool = false
    private var passiveRecoveryOwner: RecoveryOwnership?
    private var manualSafetyKey: String?
    private var brewWaitAppShotStarted: Bool = false
    private var brewWaitPassiveShotStarted: Bool = false
    private var passiveBrewWaitOwner: RecoveryOwnership?
    private var latestLeverOpeningPercent: Int?
    private var passiveShotSerial: UInt64 = 0

    // Monotonic bridge-level frame serials (never reset across reconnects) & recovery boundaries (#370)
    private var bridgeIdleSerial: UInt64 = 0
    private var bridgeSettingsSerial: UInt64 = 0
    private var bridgeSleepFirstSerial: UInt64 = 0
    private var bridgeSleepSecondSerial: UInt64 = 0
    private var recoveryAfterSettingsSerial: UInt64 = 0
    private var recoveryAfterIdleSerial: UInt64 = 0
    private var recoveryAfterSleepSerial: UInt64 = 0
    private var recoveryAfterFirstSleepSerial: UInt64 = 0
    private var recoveryAfterSecondSleepSerial: UInt64 = 0
    private var recoveryAfterBrewWaitIdleSerial: UInt64 = 0

    // Bounded read-only 0x01 recovery readback refresh scheduler (#370)
    private struct RecoveryReadbackKey: Equatable {
        let kind: MachineWriteRecoveryState.Kind
        let address: String
        let generation: UInt64
    }
    private var recoveryReadbackKeySeen: RecoveryReadbackKey?
    private var recoveryReadbackObservedAtMs: Int64 = 0
    private var lastRecoveryReadbackRefreshAtMs: Int64?
    private var recoveryReadbackRefreshInFlight: Bool = false

    private var manualShotActive: Bool { passiveShot.active }
    private var rightLeverAutoActive: Bool { passiveShot.active && passiveShot.kind == .rightLeverAuto }

    // Per-role connection serialization & shutdown lifecycle guards (prevent cross-`await` races)
    private var coffeeConnectInFlight: Bool = false
    private var scaleConnectInFlight: Bool = false
    private var staleSettingRefreshInFlight: Bool = false
    private var shutdownInFlight: Bool = false
    private var isShutDown: Bool = false
    private var shutdownSequence: UInt64 = 0
    private var lastCoffeeAuth: CoffeeAuthentication?
    private var lastCoffeeAddress: String?
    private var expectedReconnectInFlight: Bool = false

    // Monotonic generation/token bridges (never reset to 1 across reconnects or adapter swaps)
    private let coffeeDriverBridge: MonotonicGattDriverBridge
    private let scaleDriverBridge: MonotonicGattDriverBridge

    private var coffeeSession: DeviceSession!
    private var coffeeControl: CoffeeSessionControl!
    private var scaleSession: DeviceSession!
    private var scaleControl: ScaleSessionControl!
    private var extractionController: ExtractionController!

    private var activeScaleProtocolId: String?
    private var activeScaleAdapter: any ScaleProtocolAdapter = BookooScaleProtocolAdapter
    private var lastCoffeeFrame: HoyiMessage?
    private var lastCoffeeAtMs: Int64?
    private var lastAlarmBits: UInt16?
    private var lastAlarmAtMs: Int64?
    private var lastScaleObservation: ScaleObservation?
    private var scaleSampleSerial: UInt64 = 0
    /// Monotonic display/recording coordinate epoch (incremented on scale switch, disconnect/reconnect, or tare).
    private var scaleEpoch: Int64 = 1
    private var lastKnownScaleState: DeviceState = .disconnected
    private var lastObservedPassiveBaselineGen: Int = 0
    private struct PendingIdleFreshStart {
        enum Kind {
            case single(profile: CurveProfile, predictiveStop: PredictiveStopConfiguration)
            case advanced(document: CustomCurveDocument, finalTargetWeightOverrideHundredthsGram: Int?)
        }

        let kind: Kind
        let curveId: String
        let temperatureC: Int
        let generation: UInt64
        let deadlineMs: Int64
    }

    // Read-only, non-blocking 3.5 s post-stop drip observer (strictly decoupled from shot/write busy states).
    private let postStopDripObserver = PostStopDripObserver()
    private var activeShotCurveIdForDrip: String?
    private var completedPostStopDripObservation: PostStopDripObservation?
    private var completedPostStopDripResolution: PostStopDripResolution?
    private var completedPostStopDripSeq: UInt64 = 0

    private func publishPostStopDripIfTerminal(_ status: PostStopDripObserver.Status) {
        switch status {
        case .completed(let observation):
            completedPostStopDripObservation = observation
            completedPostStopDripResolution = postStopDripObserver.lastResolution
            completedPostStopDripSeq &+= 1
            notifyStateChanged()
        case .rejected:
            completedPostStopDripObservation = nil
            completedPostStopDripResolution = postStopDripObserver.lastResolution
            completedPostStopDripSeq &+= 1
            notifyStateChanged()
        case .idle, .observing:
            break
        }
    }

    private func cancelPostStopDripObserver() {
        guard postStopDripObserver.isObserving else { return }
        if let resolution = postStopDripObserver.cancel() {
            completedPostStopDripObservation = resolution.observation
            completedPostStopDripResolution = resolution
            completedPostStopDripSeq &+= 1
            notifyStateChanged()
        }
    }

    private let boilerTargetSteps = BoilerTargetSteps()
    private let autoSettingsRefresh = AutomaticSettingsRefresh()
    private var autoRefreshInFlight: Bool = false
    private var settingsReadbackGapAtMs: Int64?
    private var pendingIdleFreshStart: PendingIdleFreshStart?
    private var lastObservedSettingsSerialForBoilerProof: UInt64 = 0

    // High-frequency 0x80 extraction sample ring buffer & reactive push notifications
    private static let maxBufferedExtractionSamples = 4_096
    private var bufferedExtractionSamples: [BufferedExtractionSample] = []
    private var extractionSampleSeq: UInt64 = 0
    private var stateNotificationContinuations: [UUID: AsyncStream<Void>.Continuation] = [:]
    private var internalTickerTask: Task<Void, Never>?

    private var lastShotState: ExtractionState = .idle
    private var lastMessage: String?
    private var lastMessageSeq: UInt64 = 0

    // Multi-stage sequence runtime state (实机 BLE 编排执行待真机验收).
    private var activeSequence: SequenceExecutionController?
    private var sequenceStatusCache: SequenceExecutionController.LiveStatus?
    private var sequenceTerminalReason: String?
    private var sequenceEndedAsUnknown: Bool = false
    private var sequenceStopRequested: Bool = false
    private var sequenceStopReason: String = StopReason.manual.rawValue
    private var sequenceScaleMode: Bool = false
    private var sequenceScaleBaselineHundredths: Int?
    private var sequenceLastValidScaleAtMs: Int64?
    private var sequenceTickInFlight: Bool = false
    private var interPourPreheatInFlight: Bool = false
    private var interPourCancelInFlight: Bool = false
    private var pendingDeferredInterPourCancelAddress: String?
    private var pendingInterPourPreheatOutcome: (seq: SequenceExecutionController, runIndex: Int, targetC: Int, succeeded: Bool, unknown: Bool, atMs: Int64)?
    private var projectedSequenceFrame: HoyiMessage?
    private var pendingRawExtractionForSequence: (ExtractionTelemetry, Int64)?
    private var activeSequenceRecoveryOwner: RecoveryOwnership?

    // Multi-stage Schema 4 / `adv-preset-*` hot-switch advanced curve state (物理 0x02 热切待真机验收).
    private var activeHotSwitch: HotSwitchExecutionController?
    private var lastFinishedHotSwitch: HotSwitchExecutionController?
    private var projectedHotSwitchFrame: HoyiMessage?

    // Test-only inspection & deterministic suspension seams (no-op in production).
    var testAfterValidateCanReplaceScale: (@HoyiSessionActor () async -> Void)?
    var testAfterAttachCoffeeDriver: (@HoyiSessionActor () async -> Void)?
    var testBeforeSequenceTerminalCommit: (@HoyiSessionActor () async -> Void)?
    private(set) var lastDownlinkProbeResultForTesting: GattOperationResult?
    private(set) var lastDownlinkProbeOutcomeForTesting: CoffeeDownlinkProbeOutcome?

    var downlinkSnapshotForTesting: CoffeeDownlinkSnapshot { downlinkRecovery.snapshot }
    var coffeeDownlinkProbeBusyForTesting: Bool { coffeeSession.downlinkProbeBusy }
    var settingsTrackerStateForTesting: SettingsWriteTracker.State { settingsTracker.state }
    var sleepNowTrackerStateForTesting: SleepNowTracker.State { sleepNowTracker.state }
    var hasPendingWatchdogDeadlineForTesting: Bool { !watchdogDeadlines.isEmpty }
    var interPourPreheatInFlightForTesting: Bool { interPourPreheatInFlight }
    var hasPendingInterPourPreheatOutcomeForTesting: Bool { pendingInterPourPreheatOutcome != nil }

    func setTestAfterValidateCanReplaceScale(_ hook: (@HoyiSessionActor () async -> Void)?) {
        testAfterValidateCanReplaceScale = hook
    }

    func setTestAfterAttachCoffeeDriver(_ hook: (@HoyiSessionActor () async -> Void)?) {
        testAfterAttachCoffeeDriver = hook
    }

    func setTestBeforeSequenceTerminalCommit(_ hook: (@HoyiSessionActor () async -> Void)?) {
        testBeforeSequenceTerminalCommit = hook
    }

    public init(
        recoveryDirectory: URL,
        traceStore: TraceStore?,
        allowedStartFrames: Set<String>,
        backend: any BLECentralBackend = CoreBluetoothCentralBackend(),
        coordinator: CentralManagerCoordinator? = nil,
        clock: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        coffeeDriverFactory: CoffeeDriverFactory? = nil,
        scaleDriverFactory: ScaleDriverFactory? = nil,
        customPressureStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false },
        customCurveStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false }
    ) throws {
        self.clock = clock
        self.wallClock = {
            let comps = Calendar(identifier: .gregorian).dateComponents(
                [.year, .month, .day, .hour, .minute, .second],
                from: Date()
            )
            return WallClockDateTime(
                year: comps.year ?? 2026,
                month: comps.month ?? 1,
                day: comps.day ?? 1,
                hour: comps.hour ?? 0,
                minute: comps.minute ?? 0,
                second: comps.second ?? 0
            )
        }
        self.backend = backend
        self.traceStore = traceStore
        self.allowedStartFrames = allowedStartFrames
        self.externalCustomPressureStartPermit = customPressureStartPermit
        self.externalCustomCurveStartPermit = customCurveStartPermit
        self.coordinator = coordinator ?? CentralManagerCoordinator(backend: backend, traceStore: traceStore)

        let resolvedCoffeeFactory: CoffeeDriverFactory = coffeeDriverFactory ?? { events in
            CoreBluetoothGattDriver(
                role: .coffee,
                backend: backend,
                scaleAdapter: BookooScaleProtocolAdapter,
                managesCentralScanning: false,
                clock: clock,
                traceStore: traceStore,
                events: events
            )
        }
        let resolvedScaleFactory: ScaleDriverFactory = scaleDriverFactory ?? { adapter, events in
            CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: adapter,
                managesCentralScanning: false,
                clock: clock,
                traceStore: traceStore,
                events: events
            )
        }
        self.coffeeDriverFactory = resolvedCoffeeFactory
        self.scaleDriverFactory = resolvedScaleFactory

        try? FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)

        let shotBarrier = RecoveryPersistenceBarrier<ShotRecoveryState.Record>(
            recordURL: recoveryDirectory.appendingPathComponent("shot_recovery.json"),
            markerURL: recoveryDirectory.appendingPathComponent("shot_recovery.marker"),
            defaultRecord: ShotRecoveryState.Record(pending: false, address: nil),
            corruptedFallback: ShotRecoveryState.Record(pending: true, address: nil),
            isPending: \.pending
        )
        let machineWriteBarrier = RecoveryPersistenceBarrier<MachineWriteRecoveryState.Record>(
            recordURL: recoveryDirectory.appendingPathComponent("machine_write_recovery.json"),
            markerURL: recoveryDirectory.appendingPathComponent("machine_write_recovery.marker"),
            defaultRecord: MachineWriteRecoveryState.Record(kind: nil, address: nil),
            corruptedFallback: MachineWriteRecoveryState.Record(kind: .unknown, address: nil),
            isPending: \.pending
        )
        let tareBarrier = TarePersistenceBarrier(
            recordURL: recoveryDirectory.appendingPathComponent("scale_tare_recovery.json"),
            markerURL: recoveryDirectory.appendingPathComponent("scale_tare_recovery.marker")
        )

        self.shotBarrier = shotBarrier
        self.machineWriteBarrier = machineWriteBarrier
        self.tareBarrier = tareBarrier
        self.shotRecovery = ShotRecoveryState(
            storage: ShotRecoveryState.Storage(
                read: { shotBarrier.read() },
                write: { shotBarrier.write($0) }
            )
        )
        self.machineWriteRecovery = MachineWriteRecoveryState(
            storage: MachineWriteRecoveryState.Storage(
                read: { machineWriteBarrier.read() },
                write: { machineWriteBarrier.write($0) }
            )
        )
        self.standaloneTare = StandaloneTare(storage: .barrier(tareBarrier), clock: clock)
        self.restoredShotRecoveryOrphan = self.shotRecovery.pending
        self.restoredMachineWriteOrphan = self.machineWriteRecovery.pending

        self.coffeeDriverBridge = MonotonicGattDriverBridge(driverFactory: resolvedCoffeeFactory)
        self.scaleDriverBridge = MonotonicGattDriverBridge { events in
            resolvedScaleFactory(BookooScaleProtocolAdapter, events)
        }

        if self.machineWriteRecovery.kind == .brewWait {
            _ = self.brewPreparation.restoreUnknown()
        }

        self.writeWatchdog = MachineWriteWatchdog(
            schedule: { [weak self] delayMs, callback in
                guard let self else { return }
                self.watchdogDeadlines.append(
                    WatchdogDeadline(dueAtMs: self.clock() + delayMs, fire: callback)
                )
            },
            currentSerials: { [weak self] in
                guard let self else {
                    return MachineWriteWatchdog.Serials(
                        settings: 0,
                        cupSettings: 0,
                        cupIdle: 0,
                        sleepFirst: 0,
                        sleepSecond: 0,
                        sleep: 0
                    )
                }
                return MachineWriteWatchdog.Serials(
                    settings: self.bridgeSettingsSerial,
                    cupSettings: self.bridgeSettingsSerial,
                    cupIdle: self.bridgeIdleSerial,
                    sleepFirst: self.bridgeSleepFirstSerial,
                    sleepSecond: self.bridgeSleepSecondSerial,
                    sleep: self.bridgeIdleSerial
                )
            }
        )

        try rebuildCoffeePipeline()
        try rebuildScalePipeline(adapter: BookooScaleProtocolAdapter, protocolId: nil)
    }

    // MARK: - Pipeline Builders

    private func rebuildCoffeePipeline() throws {
        let permitBox = self.startPermitBox
        let syncBox = self.syncRefreshPermitBox
        let pressurePermit = self.externalCustomPressureStartPermit
        let curvePermit = self.externalCustomCurveStartPermit
        let session = try DeviceSession(
            role: .coffee,
            driver: coffeeDriverBridge,
            clock: clock,
            wallClock: wallClock,
            stateChanged: { [weak self] newState in
                self?.handleCoffeeStateChanged(newState)
            },
            coffeeFrame: { [weak self] frame, receivedAtMs in
                self?.handleCoffeeFrame(frame, receivedAtMs: receivedAtMs)
            },
            diagnostic: { [weak self] msg in
                self?.traceStore?.record(kind: "session.coffee", fields: ["detail": msg])
            },
            legacyVerifiedStartFrames: allowedStartFrames,
            // Real BLE custom-curve / sequence execution remains pending physical HOYI verification (待真机验收).
            customPressureStartPermit: { parameters in
                permitBox.permitsPressure(parameters, external: pressurePermit)
            },
            customCurveStartPermit: { parameters in
                permitBox.permitsCurve(parameters, external: curvePermit)
            },
            synchronizationRefreshPermit: {
                syncBox.isAllowed()
            },
            onMalformedCoffeeFrame: { [weak self] atMs in
                guard let self else { return }
                self.downlinkRecovery.onMalformedCoffeeFrame(generation: self.coffeeSession.generation, atMs: atMs)
            }
        )
        self.coffeeSession = session
        self.coffeeControl = try CoffeeSessionControl(session: session)
        _ = coffeeDriverBridge.rebind(to: session)
    }

    private func rebuildScalePipeline(adapter: any ScaleProtocolAdapter, protocolId: String?) throws {
        let scaleFactory = self.scaleDriverFactory
        let clock = self.clock
        let session = try DeviceSession(
            role: .scale,
            driver: scaleDriverBridge,
            clock: clock,
            wallClock: wallClock,
            stateChanged: { [weak self] newState in
                self?.handleScaleStateChanged(newState)
            },
            scaleObservation: { [weak self] obs in
                self?.handleScaleObservation(obs)
            },
            diagnostic: { [weak self] msg in
                self?.traceStore?.record(kind: "session.scale", fields: ["detail": msg])
            },
            scaleAdapter: adapter
        )
        let control = try ScaleSessionControl(
            session: session,
            tareState: standaloneTare,
            sampleSerial: { [weak self] in self?.scaleSampleSerial ?? 0 }
        )
        let controller = ExtractionController(
            coffee: coffeeControl,
            scale: control,
            clock: clock,
            observationSerial: { [weak self] in self?.scaleSampleSerial },
            onStopResend: { [weak self] event in
                self?.traceStore?.record(kind: "extraction.stop_resend", fields: [
                    "number": String(event.resendNumber),
                    "reason": event.reason.rawValue,
                    "elapsedMs": String(event.elapsedSinceWriteMs),
                ])
            }
        )
        self.scaleSession = session
        self.scaleControl = control
        self.extractionController = controller
        self.activeScaleAdapter = adapter
        self.activeScaleProtocolId = protocolId
        self.scaleEpoch += 1
        self.lastKnownScaleState = .disconnected
        self.lastObservedPassiveBaselineGen = 0
        self.cancelPostStopDripObserver()
        _ = scaleDriverBridge.rebind(to: session) { events in
            scaleFactory(adapter, events)
        }
    }

    // MARK: - Reactive State Push, Fast Internal Ticker & 10Hz Sample Drain

    /// Subscribes to immediate state/telemetry notifications coalesced with `.bufferingNewest(1)`.
    public func stateNotifications() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            if self.isShutDown {
                continuation.finish()
                return
            }
            self.stateNotificationContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @HoyiSessionActor [weak self] in
                    self?.stateNotificationContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    private func notifyStateChanged() {
        guard !stateNotificationContinuations.isEmpty else { return }
        for continuation in stateNotificationContinuations.values {
            continuation.yield(())
        }
    }

    /// Starts an internal high-frequency session driver loop (`100ms` default) so BLE readback
    /// deadlines and watchdogs fire promptly without waiting on slow UI polling loops.
    public func startInternalTicker(intervalMs: UInt64 = 100) {
        stopInternalTicker()
        guard !isShutDown else { return }
        let clampedMs = max(25, intervalMs)
        internalTickerTask = Task { @HoyiSessionActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(clampedMs))
                guard !Task.isCancelled, let self, !self.isShutDown else { break }
                _ = await self.tick()
            }
        }
    }

    public func stopInternalTicker() {
        internalTickerTask?.cancel()
        internalTickerTask = nil
    }

    /// Drains all buffered `0x80` extraction samples strictly newer than `afterSeq`.
    public func drainExtractionSamples(afterSeq: UInt64) -> [BufferedExtractionSample] {
        guard !bufferedExtractionSamples.isEmpty else { return [] }
        return bufferedExtractionSamples.filter { $0.seq > afterSeq }
    }

    public func clearExtractionSampleBuffer() {
        bufferedExtractionSamples.removeAll(keepingCapacity: true)
    }

    private func appendBufferedExtractionSample(_ frame: ExtractionTelemetry, receivedAtMs: Int64) {
        extractionSampleSeq &+= 1
        let sample = BufferedExtractionSample(
            seq: extractionSampleSeq,
            receivedAtMs: receivedAtMs,
            frame: frame,
            scaleObservation: lastScaleObservation,
            brewCompensationTenthsC: coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0,
            scaleReady: scaleSession.state == .ready,
            scaleEpoch: scaleEpoch,
            confirmedBeverageHundredthsGram: currentConfirmedBeverageHundredthsGram(nowMs: receivedAtMs)
        )
        if bufferedExtractionSamples.count >= Self.maxBufferedExtractionSamples {
            bufferedExtractionSamples.removeFirst(bufferedExtractionSamples.count - Self.maxBufferedExtractionSamples + 1)
        }
        bufferedExtractionSamples.append(sample)
    }

    /// Display/recording only: projects confirmed net beverage weight (`>= 0`) above an active
    /// confirmed tare baseline without modifying any tare, pump-stop, or start-gate policy.
    private func currentConfirmedBeverageHundredthsGram(nowMs: Int64) -> Int? {
        guard scaleSession.state == .ready,
              let obs = lastScaleObservation,
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: obs.hundredthsGram,
                  atMs: obs.receivedAtMs,
                  nowMs: nowMs
              ) else {
            return nil
        }
        if activeSequence != nil {
            guard sequenceScaleMode,
                  let baseline = sequenceScaleBaselineHundredths,
                  ScaleObservation.isEligibleForTargetWeight(
                      evidence: obs.evidence,
                      capabilities: scaleSession.scaleCapabilities
                  ) else {
                return nil
            }
            return max(0, obs.hundredthsGram - baseline)
        }
        if manualShotActive {
            return passiveScaleTare.confirmedBeverageHundredthsGram(
                for: obs,
                scaleReady: true,
                nowMs: nowMs
            )
        }
        return extractionController.confirmedBeverageHundredthsGram(
            for: obs,
            nowMs: nowMs
        )
    }

    // MARK: - Periodic Tick & Snapshot Projection

    public func tick() async -> LiveRuntimeSnapshot {
        let now = clock()
        drainWatchdogDeadlines(nowMs: now)
        checkPendingIdleFreshStartTimeout(nowMs: now)

        coffeeSession.tick()
        scaleSession.tick()
        scaleControl.tick()
        extractionController.tick()

        // Advance active Schema 4 / `adv-preset-*` hot-switch scheduler (time/timeout/stale-scale checks).
        if activeHotSwitch != nil {
            evaluateActiveHotSwitch(nowMs: now)
        }

        // Forward 0x02 handoff timestamp once per shot to CoffeeDownlinkRecovery.
        if let sentAt = extractionController.machineStartSentAtMs, sentAt != lastObservedStartSentAtMs {
            lastObservedStartSentAtMs = sentAt
            downlinkRecovery.onStartCommandSent(generation: coffeeSession.generation, sentAtMs: sentAt)
        }

        let currentShotState = extractionController.state
        let rawShotUnsettled = isShotUnsettled(currentShotState)

        // Advance active multi-stage sequence state machine before single-shot cleanup so
        // inter-pour `.endedObserved` transitions keep `shotRecovery` armed across rests.
        let sequenceActiveBeforeTick = activeSequence != nil
        if let seq = activeSequence {
            await processActiveSequenceTick(seq, nowMs: now)
        }
        let effectiveShotState = currentEffectiveShotState()
        let shotUnsettled = isShotUnsettled(effectiveShotState) || activeSequence != nil

        if !sequenceActiveBeforeTick && activeSequence == nil && activeShotOwnedByController && !rawShotUnsettled && !sequenceEndedAsUnknown {
            if currentShotState == .endedObserved || currentShotState == .idle {
                if currentShotState == .endedObserved,
                   let curveId = activeShotCurveIdForDrip,
                   let baseline = extractionController.displayTareBaseline,
                   scaleSession.state == .ready {
                    if extractionController.stopReason == .targetWeight,
                       let trigger = extractionController.lastStopTriggerSnapshot {
                        postStopDripObserver.begin(
                            curveId: curveId,
                            trigger: trigger,
                            baselineHundredthsGram: baseline.baselineHundredthsGram,
                            scaleEpoch: scaleEpoch,
                            stopSettledAtMs: now,
                            allowLagLearning: true
                        )
                    } else if let netAtStop = currentConfirmedBeverageHundredthsGram(nowMs: now)
                        ?? activeHotSwitch?.lastAcceptedWeightHundredthsGram {
                        postStopDripObserver.beginSettledWeightOnly(
                            curveId: curveId,
                            netAtStopHundredthsGram: netAtStop,
                            baselineHundredthsGram: baseline.baselineHundredthsGram,
                            scaleEpoch: scaleEpoch,
                            stopSettledAtMs: now
                        )
                    }
                }
                if let hs = activeHotSwitch {
                    if hs.active {
                        let early = currentShotState == .idle
                            || extractionController.stopReason == .manual
                            || extractionController.stopReason == .scaleUnavailable
                            || extractionController.stopReason == .tareUnconfirmed
                            || extractionController.stopReason == .startConditionsChanged
                        hs.markEnded(stoppedEarly: early)
                    }
                    lastFinishedHotSwitch = hs
                    activeHotSwitch = nil
                    projectedHotSwitchFrame = nil
                    startPermitBox.clearActiveAdvancedCurve()
                }
                if let owner = activeShotRecoveryOwner {
                    _ = shotRecovery.clear(owner: owner, matching: coffeeSession.address)
                } else {
                    _ = shotRecovery.clear()
                }
                activeShotRecoveryOwner = nil
                activeShotOwnedByController = false
                activeShotAddress = nil
                activeShotCurveIdForDrip = nil
                restoredShotRecoveryOrphan = false
                lastObservedStartSentAtMs = nil
                brewWaitAppShotStarted = false
            }
        }

        if postStopDripObserver.isObserving {
            publishPostStopDripIfTerminal(postStopDripObserver.tick(nowMs: now))
        }

        let isAwakeIdle = isFreshAwakeIdle(nowMs: now)
        let actions = downlinkRecovery.tick(
            nowMs: now,
            coffeeState: coffeeSession.state,
            generation: coffeeSession.generation,
            shotState: effectiveShotState,
            isMachineAwakeIdle: isAwakeIdle,
            isManualLeverActive: manualShotActive,
            canProbeNow: coffeeSession.canProbeDownlink
        )
        await executeDownlinkActions(actions)

        if effectiveShotState != lastShotState {
            let wasUnsettled = isShotUnsettled(lastShotState)
            lastShotState = effectiveShotState
            syncRefreshPermitBox.setAllowed(!isShutDown && !shutdownInFlight && !DeviceConnectionGate.unsettled(lastShotState))
            let extractionAddr = DeviceConnectionGate.unsettled(lastShotState)
                ? currentExtractionCoffeeAddress()
                : coffeeSession.address
            await coordinator.updateExtractionState(lastShotState, coffeeAddress: extractionAddr)
            if wasUnsettled && !shotUnsettled {
                let settledActions = downlinkRecovery.onShotSettled(
                    generation: coffeeSession.generation,
                    nowMs: now,
                    coffeeState: coffeeSession.state,
                    isMachineAwakeIdle: isAwakeIdle,
                    isManualLeverActive: manualShotActive,
                    canProbeNow: coffeeSession.canProbeDownlink
                )
                await executeDownlinkActions(settledActions)
            }
            notifyStateChanged()
        }

        autoRecoverUnknownReadbacks(nowMs: now)
        maybeTriggerProactiveSettingsRefresh(nowMs: now)
        if boilerTargetSteps.active && boilerTargetSteps.inFlight == nil {
            await drainBoilerTargetStepsIfIdle()
        }

        return makeSnapshot(nowMs: now)
    }

    public func snapshot() -> LiveRuntimeSnapshot {
        makeSnapshot(nowMs: clock())
    }

    private func drainWatchdogDeadlines(nowMs: Int64) {
        guard !watchdogDeadlines.isEmpty else { return }
        var remaining: [WatchdogDeadline] = []
        var due: [WatchdogDeadline] = []
        remaining.reserveCapacity(watchdogDeadlines.count)
        for item in watchdogDeadlines {
            if nowMs >= item.dueAtMs {
                due.append(item)
            } else {
                remaining.append(item)
            }
        }
        watchdogDeadlines = remaining
        for item in due {
            item.fire()
        }
    }

    private func makeSnapshot(nowMs: Int64) -> LiveRuntimeSnapshot {
        let compensation = coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0
        let corrected: Int?
        switch lastCoffeeFrame {
        case .idle(let idle):
            corrected = BrewPreparation.correctedTemperature(
                rawHundredthsC: idle.brewTemperatureHundredthsC,
                compensationTenthsC: compensation
            )
        case .extraction(let ext):
            corrected = BrewPreparation.correctedTemperature(
                rawHundredthsC: ext.brewTemperatureHundredthsC,
                compensationTenthsC: compensation
            )
        default:
            corrected = nil
        }

        let dl = downlinkRecovery.snapshot
        let sleepRaw = coffeeSession.lastIdle?.sleepStateRaw
        let schedule = coffeeSession.latestWeeklySleepSchedule(nowMs: nowMs)

        let effectiveShotState = currentEffectiveShotState()
        let shotUnsettled = isShotUnsettled(effectiveShotState) || activeSequence != nil
        let genuineShotUnknown = effectiveShotState == .outcomeUnknown
            || sequenceEndedAsUnknown
            || (restoredShotRecoveryOrphan && shotRecovery.pending)
            || (shotRecovery.pending && !shotUnsettled && !activeShotOwnedByController && !(manualShotActive && passiveArmedRecovery))
            || manualSafetyKey != nil

        let preheatUnknown = !brewWaitConsumedByActiveShot
            && (brewPreparation.state == .unknown
                || (brewRecoveryClearFailed && machineWriteRecovery.pending && machineWriteRecovery.kind == .brewWait)
                || (restoredMachineWriteOrphan && machineWriteRecovery.kind == .brewWait && !MachineRecoveryActivity.isBusy(brewPreparation.state)))

        let resolvedUnknownWriteKind = computeGenuineUnknownWriteKind()
        let exposedFrame: HoyiMessage?
        if activeSequence != nil {
            exposedFrame = projectedSequenceFrame ?? lastCoffeeFrame
        } else if activeHotSwitch != nil {
            exposedFrame = projectedHotSwitchFrame ?? lastCoffeeFrame
        } else {
            exposedFrame = lastCoffeeFrame
        }

        let canResyncUnknown = (settingsTracker.state == .unknown && coffeeSession.canRefreshUnknownBoilerSettings)
            || (sleepScheduleTracker.state == .unknown && coffeeSession.canRefreshUnknownSleepSchedule)
        let effectiveBrewTarget = boilerTargetSteps.target(
            for: .brew,
            observed: coffeeSession.lastSettings?.brewTemperatureC
        )
        let effectiveSteamTarget = boilerTargetSteps.target(
            for: .steam,
            observed: coffeeSession.lastSettings?.steamTemperatureC
        )
        let hasRawUnconfirmed = hasRawUnconfirmedMachineWriteState()
        let sleepBusy = MachineRecoveryActivity.isBusy(sleepNowTracker.state) || coffeeSession.sleepWriteBusy

        return LiveRuntimeSnapshot(
            nowMs: nowMs,
            coffeeState: coffeeSession.state,
            coffeeAddress: coffeeSession.address,
            coffeeLastFailure: coffeeSession.lastFailure,
            scaleState: scaleSession.state,
            scaleAddress: scaleSession.address,
            scaleProtocolId: activeScaleProtocolId,
            scaleCapabilities: scaleSession.state == .ready ? scaleSession.scaleCapabilities : nil,
            scaleObservation: lastScaleObservation,
            coffeeFrame: exposedFrame,
            coffeeAtMs: lastCoffeeAtMs,
            alarmBits: lastAlarmBits,
            alarmAtMs: lastAlarmAtMs,
            settings: coffeeSession.lastSettings,
            settingsAtMs: coffeeSession.settingsObservedAtMs,
            sleepSchedule: schedule,
            sleepRaw: sleepRaw,
            correctedTempHundredthsC: corrected,
            shotState: effectiveShotState,
            brewPreparationState: brewPreparation.state,
            preheatTargetC: brewPreparation.targetC,
            downlinkUnresponsive: coffeeSession.downlinkUnresponsive || dl.isControlUnresponsive,
            startUnresponsive: dl.isStartUnresponsive,
            reconnectedNotice: dl.showReconnectedNotice,
            unknownWriteKind: resolvedUnknownWriteKind,
            shotRecoveryUnknown: genuineShotUnknown,
            preheatRecoveryUnknown: preheatUnknown,
            tareStatus: standaloneTare.state,
            machineWritePendingBusy: isAnyImmediateWriteInFlight(),
            canResyncUnknownWrite: canResyncUnknown,
            lastStopReason: extractionController.stopReason,
            lastMessage: lastMessage,
            lastMessageSeq: lastMessageSeq,
            sequenceStatus: sequenceStatusCache,
            sequenceTerminalReason: sequenceTerminalReason,
            hotSwitchStatus: activeHotSwitch?.liveStatus(nowMs: nowMs),
            effectiveBrewTargetC: effectiveBrewTarget,
            effectiveSteamTargetC: effectiveSteamTarget,
            settingsReadbackGapAtMs: settingsReadbackGapAtMs,
            pendingIdleFreshStartActive: pendingIdleFreshStart != nil,
            latestExtractionSampleSeq: extractionSampleSeq,
            manualShotActive: manualShotActive,
            rightLeverAutoActive: rightLeverAutoActive,
            canDismissUnconfirmedWriteReminder: canDismissUnconfirmedWriteReminder,
            latestLeverOpeningPercent: (manualShotActive && !rightLeverAutoActive) ? latestLeverOpeningPercent : nil,
            hasRawUnconfirmedMachineWriteForRemoteControl: hasRawUnconfirmed,
            sleepWriteInProgress: sleepBusy,
            scaleEpoch: scaleEpoch,
            confirmedBeverageHundredthsGram: currentConfirmedBeverageHundredthsGram(nowMs: nowMs),
            completedPostStopDripObservation: completedPostStopDripObservation,
            completedPostStopDripResolution: completedPostStopDripResolution,
            isPostStopDripObserving: postStopDripObserver.isObserving,
            completedPostStopDripSeq: completedPostStopDripSeq
        )
    }

    /// True ONLY while a BLE command write or immediate protocol readback is actually in flight.
    /// Excludes normal thermal preheat waiting (`brewPreparation.state == .waitingTemp`), which
    /// can span minutes while warming/cooling and MUST NOT trigger false "waiting for readback"
    /// alerts or block in-band extraction starts.
    private func isAnyImmediateWriteInFlight() -> Bool {
        interPourPreheatInFlight
            || interPourCancelInFlight
            || staleSettingRefreshInFlight
            || recoveryReadbackRefreshInFlight
            || MachineRecoveryActivity.isBusy(settingsTracker.state)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || brewPreparation.state == .writing
            || brewPreparation.state == .cancelling
    }

    private func isAnyControlWriteInFlight() -> Bool {
        isAnyImmediateWriteInFlight() || brewPreparation.state == .waitingTemp
    }

    private var ongoingMachineWrite: Bool {
        switch machineWriteRecovery.kind {
        case .setting:
            return MachineRecoveryActivity.isBusy(settingsTracker.state)
                && (activeSettingRecoveryOwner == nil || machineWriteRecovery.owns(activeSettingRecoveryOwner))
        case .cupReset:
            return MachineRecoveryActivity.isBusy(cupResetTracker.state)
                && (activeCupResetRecoveryOwner == nil || machineWriteRecovery.owns(activeCupResetRecoveryOwner))
        case .sleepSchedule:
            return MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
                && (activeSleepScheduleRecoveryOwner == nil || machineWriteRecovery.owns(activeSleepScheduleRecoveryOwner))
        case .sleepNow:
            return MachineRecoveryActivity.isBusy(sleepNowTracker.state)
                && (activeSleepNowRecoveryOwner == nil || machineWriteRecovery.owns(activeSleepNowRecoveryOwner))
        case .brewWait:
            return brewPreparation.state == .cancelling
                || interPourPreheatInFlight
                || interPourCancelInFlight
        case .unknown, nil:
            return false
        }
    }

    /// True when `machineWriteRecovery` holds a safety-critical record (`.brewWait`, `.unknown`)
    /// or an actively in-flight write (`ongoingMachineWrite`). Idle residual quiet non-safety records
    /// (`.setting`, `.cupReset`, `.sleepSchedule`, `.sleepNow`) return `false` so hidden reminders
    /// never silently deadlock local user actions (#371).
    private var hasBlockingMachineWriteRecovery: Bool {
        guard let kind = machineWriteRecovery.kind else { return false }
        if MachineRecoveryWarningPolicy.isQuietNonSafety(kind) {
            return ongoingMachineWrite
        }
        if kind == .brewWait {
            if brewRecoveryClearFailed {
                return true
            }
            return MachineRecoveryWarningPolicy.warningKind(
                kind: .brewWait,
                preparation: brewPreparation.state,
                consumedByActiveShot: brewWaitConsumedByActiveShot
            ) != nil
        }
        return true
    }

    private var brewWaitConsumedByActiveShot: Bool {
        guard machineWriteRecovery.kind == .brewWait else { return false }
        let effectiveShot = currentEffectiveShotState()
        let appConsumed = brewWaitAppShotStarted
            && (isShotUnsettled(effectiveShot) || activeSequence != nil)
            && effectiveShot != .outcomeUnknown
        let passiveConsumed = brewWaitPassiveShotStarted && manualShotActive
        return appConsumed || passiveConsumed
    }

    private func hasRawUnconfirmedMachineWriteState() -> Bool {
        machineWriteRecovery.pending
            || restoredMachineWriteOrphan
            || shotRecovery.pending
            || restoredShotRecoveryOrphan
            || manualSafetyKey != nil
            || settingsTracker.state == .unknown
            || cupResetTracker.state == .unknown
            || sleepNowTracker.state == .unknown
            || sleepScheduleTracker.state == .unknown
            || brewPreparation.state == .unknown
            || isAnyControlWriteInFlight()
    }

    /// Single-source-of-truth raw safety snapshot shared 1:1 with `canAcceptRemoteSleepCommand()`.
    /// Inspects raw unfiltered recovery & in-flight state — NEVER reuses `#371` UI-silenced
    /// `unknownWriteKind` and NEVER triggers `clearQuietNonSafetyRecoveryIfIdle`.
    public func remoteSleepGateSnapshot() -> LiveRuntimeRemoteSleepGateSnapshot {
        let now = clock()
        let serviceAvailable = !isShutDown && !shutdownInFlight
        let downlinkUnresponsive = coffeeSession.downlinkUnresponsive
            || downlinkRecovery.snapshot.isControlUnresponsive
        let observedFirmware = coffeeSession.observedFirmware
        let firmwareSupported = observedFirmware?.isControlSupported == true
        let idle = coffeeSession.lastIdle
        let lastIdleAtMs = coffeeSession.lastIdleAtMs
        let idleTelemetryFresh = idle != nil && TelemetryFreshness.isFresh(atMs: lastIdleAtMs, nowMs: now)
        let sleepStateRaw = idle?.sleepStateRaw
        let alarmBits = idle?.alarmBits
        let blockingAlarm = idle.map { !CoffeeAlarmPolicy.permitsNewControl($0.alarmBits) } ?? false
        let effectiveShot = currentEffectiveShotState()
        let sequenceActive = activeSequence != nil
        let pendingFreshStart = pendingIdleFreshStart != nil
        let extractionActive = !(effectiveShot == .idle || effectiveShot == .endedObserved)
            || sequenceActive
            || activeHotSwitch != nil
            || pendingFreshStart
        let sleepBusy = MachineRecoveryActivity.isBusy(sleepNowTracker.state) || coffeeSession.sleepWriteBusy
        let controlWriteBusy = isAnyControlWriteInFlight()
            || boilerTargetSteps.active
            || autoRefreshInFlight
            || coffeeSession.sleepWriteBusy
        let anyTrackerUnknown = settingsTracker.state == .unknown
            || cupResetTracker.state == .unknown
            || sleepNowTracker.state == .unknown
            || sleepScheduleTracker.state == .unknown
            || brewPreparation.state == .unknown
        let rawUnconfirmed = hasRawUnconfirmedMachineWriteState()
        let tareState = standaloneTare.state
        let tareInFlight = tareState == .writing || tareState == .waitingZero

        return LiveRuntimeRemoteSleepGateSnapshot(
            nowMonotonicMs: now,
            serviceAvailable: serviceAvailable,
            coffeeState: coffeeSession.state,
            downlinkUnresponsive: downlinkUnresponsive,
            observedFirmware: observedFirmware,
            firmwareSupported: firmwareSupported,
            hasIdleTelemetry: idle != nil,
            lastIdleAtMs: lastIdleAtMs,
            idleTelemetryFresh: idleTelemetryFresh,
            lastCoffeeFrame: lastCoffeeFrame,
            lastCoffeeAtMs: lastCoffeeAtMs,
            sleepStateRaw: sleepStateRaw,
            alarmBits: alarmBits,
            blockingAlarm: blockingAlarm,
            shotState: effectiveShot,
            sequenceActive: sequenceActive,
            manualShotActive: manualShotActive,
            pendingIdleFreshStartActive: pendingFreshStart,
            extractionActive: extractionActive,
            brewPreparationState: brewPreparation.state,
            sleepWriteInProgress: sleepBusy,
            anyControlWriteInFlight: controlWriteBusy,
            machineWriteRecoveryPending: machineWriteRecovery.pending,
            restoredMachineWriteOrphan: restoredMachineWriteOrphan,
            shotRecoveryPending: shotRecovery.pending,
            restoredShotRecoveryOrphan: restoredShotRecoveryOrphan,
            manualSafetyActive: manualSafetyKey != nil,
            anyWriteTrackerUnknown: anyTrackerUnknown,
            hasRawUnconfirmedMachineWrite: rawUnconfirmed,
            scaleState: scaleSession.state,
            scaleTareState: tareState,
            scaleTareInFlight: tareInFlight,
            scalePreflightActive: extractionController.preparingScale,
            sequenceScaleModeActive: sequenceActive && sequenceScaleMode
        )
    }

    /// Conservative readiness predicate for remote Open MCP `sleep_coffee_machine`.
    /// Shares 1:1 predicate evaluation with `remoteSleepGateSnapshot()` — NEVER reuses `#371`
    /// UI-silenced `unknownWriteKind` and NEVER triggers `clearQuietNonSafetyRecoveryIfIdle`.
    public func canAcceptRemoteSleepCommand() -> Bool {
        remoteSleepGateSnapshot().canAcceptRemoteSleep
    }

    private func computeRawUnconfirmedMachineWriteKind() -> MachineWriteRecoveryState.Kind? {
        if settingsTracker.state == .unknown { return .setting }
        if cupResetTracker.state == .unknown { return .cupReset }
        if sleepNowTracker.state == .unknown { return .sleepNow }
        if sleepScheduleTracker.state == .unknown { return .sleepSchedule }
        if brewPreparation.state == .unknown { return .brewWait }
        // Cover .reconciled mismatched readbacks, disk-restored orphans, and failed durable clear() calls
        // on .confirmed or brew .ready without surfacing normal in-flight writes as UNKNOWN.
        if machineWriteRecovery.pending
            && (!isAnyControlWriteInFlight() || (brewRecoveryClearFailed && machineWriteRecovery.kind == .brewWait)) {
            return machineWriteRecovery.kind ?? .unknown
        }
        return nil
    }

    private func setLastMessage(_ text: String?) {
        if let text, !text.isEmpty {
            lastMessage = text
            lastMessageSeq &+= 1
        } else {
            lastMessage = nil
        }
        notifyStateChanged()
    }

    public func clearLastMessage(upToSeq: UInt64? = nil) {
        if let upToSeq, lastMessageSeq > upToSeq {
            return
        }
        lastMessage = nil
    }

    private func isAnyMachineWriteBusy() -> Bool {
        interPourPreheatInFlight
            || interPourCancelInFlight
            || MachineRecoveryActivity.isBusy(settingsTracker.state)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || MachineRecoveryActivity.isBusy(brewPreparation.state)
    }

    private func currentEffectiveShotState() -> ExtractionState {
        if sequenceEndedAsUnknown {
            return .outcomeUnknown
        }
        if activeSequence != nil, let status = sequenceStatusCache {
            switch status.phase {
            case .pouring, .resting: return .running
            case .stopping: return .stopRequested
            case .abortedIdle: return .idle
            case .endedObserved: return .endedObserved
            case .outcomeUnknown: return .outcomeUnknown
            }
        }
        if pendingIdleFreshStart != nil && extractionController.state == .idle {
            return .starting
        }
        return extractionController.state
    }

    /// UI-facing unconfirmed write kind filtered through `#371` `MachineRecoveryWarningPolicy`.
    /// Quiet non-safety residuals (`.setting`, `.cupReset`, `.sleepSchedule`, `.sleepNow`) return `nil`.
    /// Remote control gates MUST NOT reuse this method; use `canAcceptRemoteSleepCommand()` /
    /// `hasRawUnconfirmedMachineWriteForRemoteControl` instead.
    private func computeGenuineUnknownWriteKind() -> MachineWriteRecoveryState.Kind? {
        if brewRecoveryClearFailed && machineWriteRecovery.pending && machineWriteRecovery.kind == .brewWait {
            return .brewWait
        }
        let rawKind = computeRawUnconfirmedMachineWriteKind()
        return MachineRecoveryWarningPolicy.warningKind(
            kind: rawKind,
            preparation: brewPreparation.state,
            consumedByActiveShot: brewWaitConsumedByActiveShot
        )
    }

    @discardableResult
    private func clearMachineWriteRecovery(
        owner: RecoveryOwnership? = nil,
        matching address: String? = nil
    ) -> Bool {
        let cleared: Bool
        if let owner {
            if let address {
                cleared = machineWriteRecovery.clear(owner: owner, matching: address)
            } else {
                cleared = machineWriteRecovery.clear(owner: owner)
            }
        } else {
            cleared = machineWriteRecovery.clear()
        }
        if cleared {
            brewRecoveryClearFailed = false
        }
        return cleared
    }

    private func currentExtractionCoffeeAddress() -> String? {
        coffeeSession.address ?? shotRecovery.address ?? lastCoffeeAddress
    }

    // MARK: - Connection Management (Serialized per role, strict monotonic generations)

    public func connectCoffee(address: String, password: String) async throws {
        guard !isShutDown && !shutdownInFlight else {
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        guard !coffeeConnectInFlight else {
            throw BluetoothCoordinatorError.connectionRejected("Coffee connection already in progress")
        }
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw SessionError.invalidArgument("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionController.state,
            originalAddress: currentExtractionCoffeeAddress(),
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        if machineWriteRecovery.pending && !machineWriteRecovery.matchesDevice(identity.canonical) {
            if hasBlockingMachineWriteRecovery || machineWriteRecovery.kind == .brewWait {
                traceStore?.record(kind: "machine_write.device_mismatch", fields: [
                    "requested": identity.canonical,
                    "kind": machineWriteRecovery.kind?.rawValue ?? "unknown",
                ])
                throw BluetoothCoordinatorError.connectionRejected("Machine write recovery belongs to another device")
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "connect_other_device")
        }

        let auth = CoffeeAuthentication(time: wallClock(), password: password)
        _ = try auth.encode() // Validate 6-digit ASCII password before disturbing any live session.

        coffeeConnectInFlight = true
        defer { coffeeConnectInFlight = false }
        let startShutdownSeq = shutdownSequence

        // Check coordinator gate BEFORE touching coordinator.coffeeOwner.
        try await coordinator.validateCanConnectCoffee(address: identity.canonical)
        guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionController.state,
            originalAddress: currentExtractionCoffeeAddress(),
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }

        let previousCoffeeAddress = coffeeSession.address
        let previousDriverGen = coffeeDriverBridge.activeTransportGeneration
        let expectedDriverGen = coffeeDriverBridge.highestIssuedGeneration &+ 1
        guard let activeDriver = coffeeDriverBridge.activeTransportDriver else {
            throw BluetoothCoordinatorError.connectionRejected("Coffee transport driver missing")
        }
        try await coordinator.attachCoffeeDriver(
            activeDriver,
            address: identity.canonical,
            generation: expectedDriverGen
        )
        if let hook = testAfterAttachCoffeeDriver {
            await hook()
        }
        guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
            try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        // Re-check local extraction state after suspension in case startExtraction interleaved.
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionController.state,
            originalAddress: currentExtractionCoffeeAddress(),
            requestedAddress: identity.canonical
        ) else {
            if coffeeSession.state != .disconnected && coffeeSession.state != .failed,
               let previousCoffeeAddress,
               let previousDriverGen {
                await coordinator.restoreCoffeeDriver(
                    activeDriver,
                    address: previousCoffeeAddress,
                    generation: previousDriverGen
                )
            } else {
                try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
            }
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }

        downlinkRecovery.onTargetDevice(identity.canonical)
        lastCoffeeAuth = auth
        lastCoffeeAddress = identity.canonical

        do {
            try coffeeSession.connect(address: identity.canonical, authentication: auth)
        } catch {
            try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
            throw error
        }
        await coordinator.notifyDriverWaitingForScanIfNeeded()
        setLastMessage(nil)
    }

    public func disconnectCoffee() async throws {
        guard DeviceConnectionGate.mayDisconnect(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        coffeeSession.disconnect()
        try await coordinator.detachCoffeeDriver()
    }

    public func connectScale(address: String, protocolId: String) async throws {
        guard !isShutDown && !shutdownInFlight else {
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        guard !scaleConnectInFlight else {
            throw BluetoothCoordinatorError.connectionRejected("Scale connection already in progress")
        }
        scaleConnectInFlight = true
        defer { scaleConnectInFlight = false }
        let startShutdownSeq = shutdownSequence

        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayChangeScale(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        guard let adapter = ScaleAdapterRegistry.adapter(id: protocolId) else {
            throw BluetoothCoordinatorError.unknownScaleProtocol(protocolId)
        }
        // Check coordinator gate BEFORE rebuilding/closing the existing scale pipeline.
        try await coordinator.validateCanReplaceScale()
        if let hook = testAfterValidateCanReplaceScale {
            await hook()
        }
        guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        // Re-check local extraction state after suspension in case startExtraction interleaved
        // before coordinator.updateExtractionState completed.
        guard DeviceConnectionGate.mayChangeScale(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }

        try rebuildScalePipeline(adapter: adapter, protocolId: protocolId)

        let expectedDriverGen = scaleDriverBridge.highestIssuedGeneration &+ 1
        guard let activeDriver = scaleDriverBridge.activeTransportDriver else {
            throw BluetoothCoordinatorError.connectionRejected("Scale transport driver missing")
        }
        try await coordinator.attachScaleDriver(
            activeDriver,
            address: identity.canonical,
            protocolId: protocolId,
            generation: expectedDriverGen
        )
        guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
            try? await coordinator.detachScaleDriver(expectedDriver: activeDriver)
            throw BluetoothCoordinatorError.connectionRejected("Bridge shut down")
        }
        do {
            guard DeviceConnectionGate.mayChangeScale(state: extractionController.state) else {
                throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
            }
            try scaleSession.connect(address: identity.canonical)
        } catch {
            try? await coordinator.detachScaleDriver(expectedDriver: activeDriver)
            throw error
        }
        await coordinator.notifyDriverWaitingForScanIfNeeded()
        setLastMessage(nil)
    }

    public func disconnectScale() async throws {
        guard DeviceConnectionGate.mayDisconnect(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        scaleSession.disconnect()
        try await coordinator.detachScaleDriver()
    }

    // MARK: - Guarded Control Operations & Custom Curve/Sequence Authorization

    /// Stages pre-verified custom single-curve parameters resolved via `CurveLibrary` on `@MainActor`.
    /// Passing empty sets clears single-curve authorization so deleted/edited drafts cannot linger.
    public func authorizeCustomStart(
        curveId: String?,
        pressureParameters: Set<StartParameters>,
        curveParameters: Set<StartParameters>
    ) {
        startPermitBox.setAuthorizedSingleCurve(
            curveId: curveId,
            pressureParameters: pressureParameters,
            curveParameters: curveParameters
        )
    }

    private func isStartParametersValidated(_ parameters: StartParameters) -> Bool {
        let frameHex = (try? CoffeeCommands.start(parameters).frame.hex) ?? ""
        if !frameHex.isEmpty && allowedStartFrames.contains(frameHex) {
            return true
        }
        if CustomPressureStartPolicy.permits(parameters)
            && startPermitBox.permitsPressure(parameters, external: externalCustomPressureStartPermit) {
            return true
        }
        if CustomCurveStartPolicy.permits(parameters)
            && CustomCurveFirmwarePolicy.permits(parameters, firmware: coffeeSession.observedFirmware)
            && startPermitBox.permitsCurve(parameters, external: externalCustomCurveStartPermit) {
            return true
        }
        return false
    }

    private func isSequenceRunPermitted(_ parameters: StartParameters) -> Bool {
        guard parameters.slot == 7 else { return false }
        if CustomCurveStartPolicy.permits(parameters)
            && CustomCurveFirmwarePolicy.permits(parameters, firmware: coffeeSession.observedFirmware)
            && startPermitBox.permitsCurve(parameters, external: externalCustomCurveStartPermit) {
            return true
        }
        if CustomPressureStartPolicy.permits(parameters)
            && startPermitBox.permitsPressure(parameters, external: externalCustomPressureStartPermit) {
            return true
        }
        return false
    }

    private func studioTemperatureMismatch(targetC: Int, nowMs: Int64) -> (correctedHundredths: Int, targetC: Int)? {
        guard let settings = coffeeSession.lastSettings,
              settings.studioMode,
              let idle = coffeeSession.lastIdle,
              TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: nowMs) else {
            return nil
        }
        let corrected = BrewTemperaturePolicy.correctedTemperature(
            rawHundredthsC: idle.brewTemperatureHundredthsC,
            compensationTenthsC: settings.brewCompensationTenthsC
        )
        guard !BrewTemperaturePolicy.isAtTarget(correctedHundredthsC: corrected, targetC: targetC) else {
            return nil
        }
        return (correctedHundredths: corrected, targetC: targetC)
    }

    private func diagnoseRecoveryBlock() -> (traceReason: String, userMessage: String)? {
        if activeSequence != nil {
            return ("active_sequence", "Active multi-stage sequence is already running")
        }
        if let hs = activeHotSwitch, hs.active {
            return ("active_hotswitch", "Active advanced curve extraction is already running")
        }
        if manualShotActive {
            return ("manual_shot_active", "Physical lever extraction is active")
        }
        if sequenceEndedAsUnknown || restoredShotRecoveryOrphan || shotRecovery.pending || manualSafetyKey != nil {
            return ("shot_recovery_pending", "Unresolved shot recovery state requires confirmation before starting")
        }
        if let unknownKind = computeGenuineUnknownWriteKind() {
            return ("unknown_write_\(unknownKind.rawValue)", "Unresolved \(unknownKind.rawValue) write recovery requires confirmation before starting")
        }
        if isAnyImmediateWriteInFlight() || hasBlockingMachineWriteRecovery {
            let kind = machineWriteRecovery.kind?.rawValue ?? "pending"
            return ("machine_write_pending_\(kind)", "Machine write (\(kind)) is still waiting for readback confirmation")
        }
        return nil
    }

    private func diagnoseStartRejection(
        parameters: StartParameters,
        targetHundredthsGram: Int,
        nowMs: Int64,
        isSequence: Bool
    ) -> (traceReason: String, userMessage: String) {
        if coffeeSession.state != .ready {
            return ("coffee_not_ready", "Coffee machine is not ready (\(coffeeSession.state.rawValue))")
        }
        if coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive {
            return ("downlink_unresponsive", "Coffee machine downlink is unresponsive; reconnect required")
        }
        guard coffeeSession.lastSettings != nil else {
            return ("settings_missing", "Coffee machine settings have not been synced yet")
        }
        guard let idle = coffeeSession.lastIdle,
              TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: nowMs) else {
            return ("idle_not_fresh", "Coffee machine idle telemetry is stale (>1.5s)")
        }
        if idle.sleepStateRaw == 1 {
            return ("machine_asleep", "Coffee machine is asleep")
        }
        if idle.sleepStateRaw != 0 {
            return ("sleep_state_unknown", "Coffee machine sleep state is unknown")
        }
        if !CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits) {
            return ("blocking_alarm_\(String(format: "0x%04X", idle.alarmBits))", "Blocking hardware alarm active (\(String(format: "0x%04X", idle.alarmBits)))")
        }
        if let mismatch = studioTemperatureMismatch(targetC: parameters.temperatureC, nowMs: nowMs) {
            let currentText = String(format: "%.1f", Double(mismatch.correctedHundredths) / 100.0)
            return (
                "studio_temp_mismatch(corrected=\(String(format: "%.2f", Double(mismatch.correctedHundredths) / 100.0))C,target=\(mismatch.targetC)C)",
                "Studio mode temperature mismatch: boiler is \(currentText)°C, curve requires \(mismatch.targetC)°C (±1.0°C). Preheat to \(mismatch.targetC)°C first."
            )
        }
        if coffeeSession.sleepWriteBusy {
            return ("sleep_write_active", "Weekly sleep schedule write is in progress")
        }
        if !coffeeSession.isStartPermitted(parameters) {
            return ("profile_not_permitted", "Curve parameters are not permitted for current firmware")
        }
        if extractionController.state != .idle && extractionController.state != .endedObserved {
            return ("extraction_state_\(extractionController.state.rawValue)", "Previous extraction is not idle (\(extractionController.state.rawValue))")
        }
        if !scaleControl.startAllowed {
            return ("scale_tare_unresolved", "Unresolved scale tare blocks extraction start")
        }
        if targetHundredthsGram > 0 {
            if !scaleControl.ready || !scaleControl.capabilities.eligibleForTargetWeight {
                return ("scale_not_ready", "Scale is not ready or ineligible for target-weight stop")
            }
            if let obs = lastScaleObservation,
               !ScaleReadingPolicy.isFresh(hundredthsGram: obs.hundredthsGram, atMs: obs.receivedAtMs, nowMs: nowMs) {
                return ("scale_weight_stale", "Scale weight reading is stale (>1.5s)")
            }
            if lastScaleObservation == nil {
                return ("scale_weight_missing", "Waiting for live scale weight reading")
            }
        }
        return (
            isSequence ? "sequence_safety_gate_rejected" : "safety_gate_rejected",
            isSequence ? "Sequence start rejected by safety gate" : "Extraction start rejected by safety gate"
        )
    }

    private static func gateBlockMessage(_ block: ExtractionStartGate.Block) -> String {
        switch block {
        case .curveMissing: return "未选择萃取曲线 / No extraction curve selected"
        case .curveUnverified: return "当前曲线暂不支持直接启动 / Selected curve is unavailable for direct start"
        case .extractionUnsettled: return "上一杯萃取正在收尾，请稍候 / Previous extraction is still settling"
        case .coffeeNotReady: return "咖啡机未连接或尚未就绪 / Coffee machine is not connected and ready"
        case .downlinkUnresponsive: return "咖啡机暂无响应，请重连或重启电源 / Machine not responding; reconnect required"
        case .idleNotFresh: return "设备数据超过 1.5s 未更新，请稍候 / Machine data paused (>1.5s)"
        case .asleep: return "咖啡机处于休眠状态，请先唤醒 / Coffee machine is asleep"
        case .sleepUnknown: return "暂未确认咖啡机待机状态，请稍候 / Machine standby state unavailable"
        case .scaleNotReady: return "此曲线需连接电子秤后启动 / Connect a scale for this target-weight curve"
        case .weightNotFresh: return "电子秤读数超过 1.5s 未更新，请稍候 / Scale reading paused (>1.5s)"
        case .scaleControlUnverified: return "当前电子秤不支持按重停机 / Connected scale does not support stop-by-weight"
        case .alarm: return "咖啡机存在告警，暂不可启动 / Machine alarm prevents starting"
        }
    }

    // Real BLE custom-curve execution remains pending physical HOYI verification (待真机验收).
    public func startExtraction(
        profile: CurveProfile,
        predictiveStop: PredictiveStopConfiguration = .disabled
    ) async -> String? {
        let now = clock()
        pendingIdleFreshStart = nil
        cancelPostStopDripObserver()
        traceStore?.record(kind: "coffee.start.attempt", fields: [
            "kind": "single",
            "curveId": profile.id,
            "targetC": String(profile.parameters.temperatureC),
            "targetG": String(profile.targetHundredthsGram),
            "studio": String(coffeeSession.lastSettings?.studioMode ?? false),
        ])
        if let recoveryBlock = diagnoseRecoveryBlock() {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "single",
                "curveId": profile.id,
                "reason": recoveryBlock.traceReason,
            ])
            return recoveryBlock.userMessage
        }
        let block = ExtractionStartGate.block(
            targetHundredthsGram: profile.targetHundredthsGram,
            validated: isStartParametersValidated(profile.parameters),
            coffee: coffeeSession.state,
            coffeeFrame: lastCoffeeFrame,
            coffeeAt: lastCoffeeAtMs,
            scale: scaleSession.state,
            weightAt: lastScaleObservation?.receivedAtMs,
            now: now,
            shot: extractionController.state,
            scaleControlValidated: scaleSession.scaleCapabilities.eligibleForTargetWeight,
            downlinkUnresponsive: coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive
        )
        if let block {
            if block == .idleNotFresh,
               canDeferStartAcrossReadbackGap(temperatureC: profile.parameters.temperatureC, nowMs: now) {
                let gapDeadline = (settingsReadbackGapAtMs ?? now) + 4_000
                pendingIdleFreshStart = PendingIdleFreshStart(
                    kind: .single(profile: profile, predictiveStop: predictiveStop),
                    curveId: profile.id,
                    temperatureC: profile.parameters.temperatureC,
                    generation: coffeeSession.generation,
                    deadlineMs: min(gapDeadline, now + 3_000)
                )
                clearExtractionSampleBuffer()
                traceStore?.record(kind: "coffee.start.deferred_readback_gap", fields: [
                    "kind": "single",
                    "curveId": profile.id,
                ])
                notifyStateChanged()
                return nil
            }
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "single",
                "curveId": profile.id,
                "reason": "gate_block=\(block.rawValue)",
            ])
            return Self.gateBlockMessage(block)
        }
        if let mismatch = studioTemperatureMismatch(targetC: profile.parameters.temperatureC, nowMs: now) {
            let currentText = String(format: "%.1f", Double(mismatch.correctedHundredths) / 100.0)
            let traceReason = "studio_temp_mismatch(corrected=\(String(format: "%.2f", Double(mismatch.correctedHundredths) / 100.0))C,target=\(mismatch.targetC)C)"
            let userMsg = "Studio mode temperature mismatch: boiler is \(currentText)°C, curve requires \(mismatch.targetC)°C (±1.0°C). Preheat to \(mismatch.targetC)°C first."
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "single",
                "curveId": profile.id,
                "reason": traceReason,
            ])
            return userMsg
        }
        clearQuietNonSafetyRecoveryIfIdle(reason: "shot_start")
        guard let address = coffeeSession.address, shotRecovery.arm(address) else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "single",
                "curveId": profile.id,
                "reason": "shot_recovery_arm_failed",
            ])
            return "Unable to persist shot recovery marker"
        }
        clearExtractionSampleBuffer()
        lastFinishedHotSwitch = nil
        projectedHotSwitchFrame = nil
        let owner = shotRecovery.captureOwnership()
        activeShotRecoveryOwner = owner
        activeShotOwnedByController = true
        activeShotAddress = address
        activeShotCurveIdForDrip = profile.id
        sequenceTerminalReason = nil

        let started = extractionController.start(
            parameters: profile.parameters,
            targetHundredthsGram: profile.targetHundredthsGram,
            compensationHundredthsGram: profile.compensationHundredthsGram,
            predictiveStop: predictiveStop,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.shotRecovery.owns(owner)
                    && self.coffeeSession.state == .ready
                    && !self.manualShotActive
                    && !self.isAnyImmediateWriteInFlight()
                    && !self.hasBlockingMachineWriteRecovery
            }
        )
        if !started {
            if let owner {
                _ = shotRecovery.clear(owner: owner, matching: address)
            }
            activeShotRecoveryOwner = nil
            activeShotOwnedByController = false
            activeShotAddress = nil
            activeShotCurveIdForDrip = nil
            let diag = diagnoseStartRejection(
                parameters: profile.parameters,
                targetHundredthsGram: profile.targetHundredthsGram,
                nowMs: clock(),
                isSequence: false
            )
            traceStore?.record(kind: "coffee.start.rejected", fields: [
                "kind": "single",
                "curveId": profile.id,
                "reason": diag.traceReason,
            ])
            return diag.userMessage
        }
        if brewPreparation.state == .ready || brewPreparation.state == .waitingTemp {
            brewPreparation.consumed()
            if machineWriteRecovery.kind == .brewWait {
                brewWaitAppShotStarted = true
            }
        }
        lastShotState = extractionController.state
        syncRefreshPermitBox.setAllowed(false)
        await coordinator.updateExtractionState(lastShotState, coffeeAddress: address)
        return nil
    }

    /// Hard guard mirroring `MachineLeverRecipeResolver`: Schema 4 / `adv-preset-*` advanced curves
    /// are App-only (`0x02` hot-switch) and MUST NEVER be written to machine lever EEPROM (`0x08`).
    public nonisolated static func permitsLeverRecipeWrite(
        curveId: String,
        document: CustomCurveDocument? = nil
    ) -> Bool {
        if AdvancedCurveProfile.isPresetId(curveId) {
            return false
        }
        if let document, document.isAdvancedMode || document.isBuiltInPreset {
            return false
        }
        return true
    }

    /// Read-only status of the active or most recently completed advanced curve execution.
    public var lastHotSwitchStatus: HotSwitchExecutionController.LiveStatus? {
        (activeHotSwitch ?? lastFinishedHotSwitch)?.liveStatus(nowMs: clock())
    }

    /// Builds persisted `HotSwitchStageMarker` records aligned to recorded sample timestamps
    /// (`stage-markers-<id>.tsv`) for the active or most recently finished advanced curve shot.
    public func buildActiveHotSwitchStageMarkers(points: [Int64]) -> [HotSwitchStageMarker] {
        (activeHotSwitch ?? lastFinishedHotSwitch)?.buildPersistedStageMarkers(points: points) ?? []
    }

    /// Starts a Schema 4 / `adv-preset-*` multi-stage advanced curve on live BLE via
    /// `HotSwitchExecutionController` (物理 `0x02` 实时热切待真机验收).
    ///
    /// Safety invariants:
    /// - Enforces unscaled start block whenever `profile.requiresScale` and scale weight-control is not active.
    /// - Passes `targetHundredthsGram = 0` and `requirePreflightTareBaseline = profile.requiresScale` to
    ///   underlying `ExtractionController.start(...)` so single-stage `ExtractionPolicy` never races
    ///   `HotSwitchExecutionController` for `.targetWeight` pump stop.
    /// - Never writes `0x08` lever EEPROM frames.
    public func startAdvancedExtraction(
        document: CustomCurveDocument,
        finalTargetWeightOverrideHundredthsGram: Int? = nil
    ) async -> String? {
        let now = clock()
        pendingIdleFreshStart = nil
        cancelPostStopDripObserver()
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard let profile = document.advancedProfile else {
            return "Curve is not an advanced hot-switch profile"
        }
        do {
            try document.validate()
        } catch {
            return error.localizedDescription
        }
        let effectiveFinalTarget = HotSwitchExecutionController.effectiveFinalTargetWeightHundredthsGram(
            profile: profile,
            overrideHundredthsGram: finalTargetWeightOverrideHundredthsGram
        )
        traceStore?.record(kind: "coffee.start.attempt", fields: [
            "kind": "advanced",
            "curveId": document.id,
            "targetC": String(document.temperatureC),
            "targetG": String(effectiveFinalTarget),
            "stages": String(profile.stages.count),
            "requiresScale": String(profile.requiresScale),
            "studio": String(coffeeSession.lastSettings?.studioMode ?? false),
        ])
        if let recoveryBlock = diagnoseRecoveryBlock() {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "advanced",
                "curveId": document.id,
                "reason": recoveryBlock.traceReason,
            ])
            return recoveryBlock.userMessage
        }

        // Validate every stage's wire frame against HotSwitchFramePolicy and current firmware before starting Stage 0.
        var allStagesPermitted = true
        for stageIdx in profile.stages.indices {
            guard let params = try? profile.buildStageParameters(
                stageIndex: stageIdx,
                temperatureC: document.temperatureC,
                remainingSafetyWaterMl: profile.totalSafetyWaterBudgetMl
            ),
            HotSwitchFramePolicy.permits(params),
            CustomCurveFirmwarePolicy.permits(params, firmware: coffeeSession.observedFirmware) else {
                allStagesPermitted = false
                break
            }
        }
        guard let stage0Params = try? profile.buildStageParameters(
            stageIndex: 0,
            temperatureC: document.temperatureC,
            remainingSafetyWaterMl: profile.totalSafetyWaterBudgetMl
        ) else {
            return Self.gateBlockMessage(.curveUnverified)
        }

        let gateTargetHg = profile.requiresScale ? max(effectiveFinalTarget, 100) : 0
        let scaleControlActive = scaleSession.scaleCapabilities.eligibleForTargetWeight
            && scaleSession.scaleCapabilities.supportsAnyTare
        let block = ExtractionStartGate.block(
            targetHundredthsGram: gateTargetHg,
            validated: allStagesPermitted && HotSwitchFramePolicy.permits(stage0Params),
            coffee: coffeeSession.state,
            coffeeFrame: lastCoffeeFrame,
            coffeeAt: lastCoffeeAtMs,
            scale: scaleSession.state,
            weightAt: lastScaleObservation?.receivedAtMs,
            now: now,
            shot: extractionController.state,
            scaleControlValidated: scaleControlActive,
            downlinkUnresponsive: coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive
        )
        if let block {
            if block == .idleNotFresh,
               canDeferStartAcrossReadbackGap(temperatureC: document.temperatureC, nowMs: now) {
                let gapDeadline = (settingsReadbackGapAtMs ?? now) + 4_000
                pendingIdleFreshStart = PendingIdleFreshStart(
                    kind: .advanced(
                        document: document,
                        finalTargetWeightOverrideHundredthsGram: finalTargetWeightOverrideHundredthsGram
                    ),
                    curveId: document.id,
                    temperatureC: document.temperatureC,
                    generation: coffeeSession.generation,
                    deadlineMs: min(gapDeadline, now + 3_000)
                )
                clearExtractionSampleBuffer()
                traceStore?.record(kind: "coffee.start.deferred_readback_gap", fields: [
                    "kind": "advanced",
                    "curveId": document.id,
                ])
                notifyStateChanged()
                return nil
            }
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "advanced",
                "curveId": document.id,
                "reason": "gate_block=\(block.rawValue)",
            ])
            return Self.gateBlockMessage(block)
        }
        if let mismatch = studioTemperatureMismatch(targetC: document.temperatureC, nowMs: now) {
            let currentText = String(format: "%.1f", Double(mismatch.correctedHundredths) / 100.0)
            let traceReason = "studio_temp_mismatch(corrected=\(String(format: "%.2f", Double(mismatch.correctedHundredths) / 100.0))C,target=\(mismatch.targetC)C)"
            let userMsg = "Studio mode temperature mismatch: boiler is \(currentText)°C, curve requires \(mismatch.targetC)°C (±1.0°C). Preheat to \(mismatch.targetC)°C first."
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "advanced",
                "curveId": document.id,
                "reason": traceReason,
            ])
            return userMsg
        }

        let controller: HotSwitchExecutionController
        do {
            controller = try HotSwitchExecutionController(
                curveId: document.id,
                curveName: document.name,
                profile: profile,
                temperatureC: document.temperatureC,
                startedAtMs: now,
                initiallyRunning: false,
                finalTargetWeightOverrideHundredthsGram: finalTargetWeightOverrideHundredthsGram
            )
        } catch {
            return error.localizedDescription
        }

        clearQuietNonSafetyRecoveryIfIdle(reason: "shot_start_advanced")
        guard let address = coffeeSession.address, shotRecovery.arm(address) else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "advanced",
                "curveId": document.id,
                "reason": "shot_recovery_arm_failed",
            ])
            return "Unable to persist shot recovery marker"
        }

        clearExtractionSampleBuffer()
        lastFinishedHotSwitch = nil
        projectedHotSwitchFrame = nil
        startPermitBox.setActiveAdvancedCurve(
            curveId: document.id,
            temperatureC: document.temperatureC,
            profile: profile
        )
        let owner = shotRecovery.captureOwnership()
        activeHotSwitch = controller
        activeShotRecoveryOwner = owner
        activeShotOwnedByController = true
        activeShotAddress = address
        activeShotCurveIdForDrip = document.id
        sequenceTerminalReason = nil

        // Anti-race contract: pass targetHundredthsGram = 0 and requirePreflightTareBaseline = profile.requiresScale
        // so single-stage ExtractionPolicy never arms TARGET_WEIGHT while preflight tare & displayTareBaseline stay intact.
        let started = extractionController.start(
            parameters: stage0Params,
            targetHundredthsGram: 0,
            compensationHundredthsGram: 0,
            predictiveStop: .disabled,
            suppressAutomaticTare: true,
            requirePreflightTareBaseline: profile.requiresScale,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.shotRecovery.owns(owner)
                    && self.activeHotSwitch === controller
                    && self.coffeeSession.state == .ready
                    && !self.manualShotActive
                    && !self.isAnyImmediateWriteInFlight()
                    && !self.hasBlockingMachineWriteRecovery
            }
        )
        if !started {
            activeHotSwitch = nil
            projectedHotSwitchFrame = nil
            startPermitBox.clearActiveAdvancedCurve()
            if let owner {
                _ = shotRecovery.clear(owner: owner, matching: address)
            }
            activeShotRecoveryOwner = nil
            activeShotOwnedByController = false
            activeShotAddress = nil
            activeShotCurveIdForDrip = nil
            let diag = diagnoseStartRejection(
                parameters: stage0Params,
                targetHundredthsGram: gateTargetHg,
                nowMs: clock(),
                isSequence: false
            )
            traceStore?.record(kind: "coffee.start.rejected", fields: [
                "kind": "advanced",
                "curveId": document.id,
                "reason": diag.traceReason,
            ])
            return diag.userMessage
        }
        if extractionController.state == .running {
            controller.onRunningStarted(nowMs: clock())
        }
        if brewPreparation.state == .ready || brewPreparation.state == .waitingTemp {
            brewPreparation.consumed()
            if machineWriteRecovery.kind == .brewWait {
                brewWaitAppShotStarted = true
            }
        }
        lastShotState = extractionController.state
        syncRefreshPermitBox.setAllowed(false)
        await coordinator.updateExtractionState(lastShotState, coffeeAddress: address)
        notifyStateChanged()
        return nil
    }

    /// Starts a multi-stage `CurveSequenceDocument` on live BLE (`待真机验收`).
    ///
    /// Safety invariants:
    /// - Every planned run must pass slot-7 protocol, firmware, and explicit permit verification.
    /// - Inter-pour `0x11 brewWait` and 90s rest timeout are enforced by `SequenceExecutionController`.
    /// - Any `OUTCOME_UNKNOWN`, mid-sequence disconnect, blocking alarm, or rest timeout immediately
    ///   aborts all remaining pours with ZERO automatic retry.
    public func startSequence(
        document: CurveSequenceDocument,
        shotId: String = UUID().uuidString.lowercased(),
        totalTargetHundredthsGram: Int = 0,
        scaleMode: Bool = false
    ) async -> String? {
        let now = clock()
        cancelPostStopDripObserver()
        traceStore?.record(kind: "coffee.start.attempt", fields: [
            "kind": "sequence",
            "curveId": document.id,
            "targetG": String(scaleMode ? max(0, totalTargetHundredthsGram) : 0),
            "studio": String(coffeeSession.lastSettings?.studioMode ?? false),
        ])
        guard !isShutDown && !shutdownInFlight else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "bridge_shut_down",
            ])
            return "Bridge shut down"
        }
        if let recoveryBlock = diagnoseRecoveryBlock() {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": recoveryBlock.traceReason,
            ])
            return recoveryBlock.userMessage
        }
        do {
            try document.validate()
        } catch {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "sequence_invalid",
            ])
            return error.localizedDescription
        }
        let runs = document.buildRuns()
        guard (2...20).contains(runs.count), let firstRun = runs.first else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "sequence_run_count_invalid",
            ])
            return "Sequence requires 2...20 valid planned runs"
        }
        guard runs.allSatisfy({ isSequenceRunPermitted($0.parameters) }) else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "profile_not_permitted",
            ])
            return Self.gateBlockMessage(.curveUnverified)
        }

        let effectiveTarget = scaleMode ? max(0, totalTargetHundredthsGram) : 0
        let block = ExtractionStartGate.block(
            targetHundredthsGram: effectiveTarget,
            validated: true,
            coffee: coffeeSession.state,
            coffeeFrame: lastCoffeeFrame,
            coffeeAt: lastCoffeeAtMs,
            scale: scaleSession.state,
            weightAt: lastScaleObservation?.receivedAtMs,
            now: now,
            shot: extractionController.state,
            scaleControlValidated: scaleSession.scaleCapabilities.eligibleForTargetWeight,
            downlinkUnresponsive: coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive
        )
        if let block {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "gate_block=\(block.rawValue)",
            ])
            return Self.gateBlockMessage(block)
        }
        if let mismatch = studioTemperatureMismatch(targetC: firstRun.parameters.temperatureC, nowMs: now) {
            let currentText = String(format: "%.1f", Double(mismatch.correctedHundredths) / 100.0)
            let traceReason = "studio_temp_mismatch(corrected=\(String(format: "%.2f", Double(mismatch.correctedHundredths) / 100.0))C,target=\(mismatch.targetC)C)"
            let userMsg = "Studio mode temperature mismatch: boiler is \(currentText)°C, sequence start requires \(mismatch.targetC)°C (±1.0°C). Preheat to \(mismatch.targetC)°C first."
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": traceReason,
            ])
            return userMsg
        }

        // Capture explicit net-weight baseline for scale-mode sequences so an un-tared carafe never
        // triggers a false instant TARGET_WEIGHT stop, and verify scale observation eligibility.
        var capturedScaleBaseline: Int?
        var capturedScaleAtMs: Int64?
        if scaleMode {
            guard scaleSession.state == .ready,
                  let obs = lastScaleObservation,
                  ScaleObservation.isEligibleForTargetWeight(
                      evidence: obs.evidence,
                      capabilities: scaleSession.scaleCapabilities
                  ),
                  ScaleReadingPolicy.isFresh(
                      hundredthsGram: obs.hundredthsGram,
                      atMs: obs.receivedAtMs,
                      nowMs: now
                  ) else {
                traceStore?.record(kind: "coffee.start.blocked", fields: [
                    "kind": "sequence",
                    "curveId": document.id,
                    "reason": "scale_not_ready",
                ])
                return Self.gateBlockMessage(.scaleNotReady)
            }
            capturedScaleBaseline = obs.hundredthsGram
            capturedScaleAtMs = obs.receivedAtMs
        }

        let controller: SequenceExecutionController
        do {
            controller = try SequenceExecutionController(
                document: document,
                runs: runs,
                shotId: shotId,
                scaleMode: scaleMode,
                totalTargetHundredthsGram: effectiveTarget,
                startedAtMs: now
            )
        } catch {
            return error.localizedDescription
        }

        clearQuietNonSafetyRecoveryIfIdle(reason: "sequence_start")
        guard let address = coffeeSession.address, shotRecovery.arm(address) else {
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": "shot_recovery_arm_failed",
            ])
            return "Unable to persist shot recovery marker"
        }
        let owner = shotRecovery.captureOwnership()
        lastFinishedHotSwitch = nil
        projectedHotSwitchFrame = nil
        startPermitBox.setActiveSequence(documentId: document.id, runs: runs)
        activeSequence = controller
        activeSequenceRecoveryOwner = owner
        activeShotRecoveryOwner = owner
        activeShotOwnedByController = true
        activeShotAddress = address
        sequenceStopRequested = false
        sequenceStopReason = StopReason.manual.rawValue
        sequenceScaleMode = scaleMode
        sequenceScaleBaselineHundredths = capturedScaleBaseline
        sequenceLastValidScaleAtMs = capturedScaleAtMs
        sequenceTerminalReason = nil
        sequenceEndedAsUnknown = false
        pendingInterPourPreheatOutcome = nil
        projectedSequenceFrame = nil
        pendingRawExtractionForSequence = nil
        sequenceStatusCache = await controller.liveStatus(nowMs: now)

        let started = extractionController.start(
            parameters: firstRun.parameters,
            targetHundredthsGram: 0,
            compensationHundredthsGram: 0,
            suppressAutomaticTare: true,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.activeSequence === controller
                    && !self.sequenceStopRequested
                    && self.shotRecovery.owns(owner)
                    && self.coffeeSession.state == .ready
                    && !self.manualShotActive
                    && !self.isAnyImmediateWriteInFlight()
                    && !self.hasBlockingMachineWriteRecovery
                    && !self.hasBlockingAlarmNow(nowMs: self.clock())
            }
        )
        if !started {
            startPermitBox.clearActiveSequence()
            activeSequence = nil
            activeSequenceRecoveryOwner = nil
            sequenceStatusCache = nil
            resetSequenceScaleTracking()
            if let owner {
                _ = shotRecovery.clear(owner: owner, matching: address)
            }
            activeShotRecoveryOwner = nil
            activeShotOwnedByController = false
            activeShotAddress = nil
            let diag = diagnoseStartRejection(
                parameters: firstRun.parameters,
                targetHundredthsGram: 0,
                nowMs: clock(),
                isSequence: true
            )
            traceStore?.record(kind: "coffee.start.rejected", fields: [
                "kind": "sequence",
                "curveId": document.id,
                "reason": diag.traceReason,
            ])
            return diag.userMessage
        }
        if brewPreparation.state == .ready || brewPreparation.state == .waitingTemp {
            brewPreparation.consumed()
            if machineWriteRecovery.kind == .brewWait {
                brewWaitAppShotStarted = true
            }
        }
        lastShotState = .running
        syncRefreshPermitBox.setAllowed(false)
        await coordinator.updateExtractionState(.running, coffeeAddress: address)
        return nil
    }

    public func stopExtraction() {
        if pendingIdleFreshStart != nil {
            pendingIdleFreshStart = nil
            notifyStateChanged()
            return
        }
        if activeSequence != nil {
            sequenceStopRequested = true
            sequenceStopReason = StopReason.manual.rawValue
            if isShotUnsettled(extractionController.state) || sequenceStatusCache?.phase == .pouring {
                extractionController.manualStop()
            }
            downlinkRecovery.onManualStopRequested(generation: coffeeSession.generation, nowMs: clock())
            return
        }
        if let hs = activeHotSwitch {
            hs.markStoppedManually()
        }
        extractionController.manualStop()
        downlinkRecovery.onManualStopRequested(generation: coffeeSession.generation, nowMs: clock())
    }

    public func stopSequence(reason: String = StopReason.manual.rawValue) async {
        guard let seq = activeSequence else {
            extractionController.manualStop()
            return
        }
        sequenceStopRequested = true
        sequenceStopReason = reason
        let needsStop = await seq.requestStop(reason: reason)
        if needsStop {
            extractionController.manualStop()
        }
        downlinkRecovery.onManualStopRequested(generation: coffeeSession.generation, nowMs: clock())
        await processActiveSequenceTick(seq, nowMs: clock())
    }

    public func startPreheat(targetC: Int, profileId: String) -> String? {
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "存在未确认的萃取记录，请先核对恢复 / Unresolved shot recovery blocks preheat"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "萃取进行中，暂不可预热 / Extraction active blocks preheat"
        }
        if brewPreparation.state == .waitingTemp {
            if brewPreparation.targetC == targetC {
                _ = brewPreparation.adoptProfile(profileId, target: targetC)
                return nil
            }
            return "正在预热中，请先取消当前预热 / Preheat is already in progress; cancel first"
        }
        if isAnyImmediateWriteInFlight() {
            return "上一条机器指令正在等待回读，请稍候 / Previous machine write is in flight; please wait"
        }
        guard !hasBlockingMachineWriteRecovery else {
            return "存在未确认的写入记录，请先核对恢复 / Unresolved recovery state blocks preheat"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        guard let settings = coffeeSession.lastSettings, settings.studioMode else {
            return "需开启 Studio 模式才能预热 / Studio mode required for preheat"
        }
        if let capWarning = OneShotBrewOverride.preheatCapWarning(
            requestedTemperatureC: targetC,
            studioMode: settings.studioMode,
            firmwareInteger: settings.firmwareInteger
        ) {
            return capWarning
        }
        guard settings.brewHeating else {
            return "冲泡锅炉加热已关闭，请先开启冲泡锅炉加热再预热 / Brew boiler heating is off; enable brew heating before preheating"
        }
        // Holding ready from a prior preheat: adopt if same target, otherwise consume and re-arm cleanly.
        if brewPreparation.state == .ready {
            if brewPreparation.targetC == targetC {
                _ = brewPreparation.adoptProfile(profileId, target: targetC)
                return nil
            }
            brewPreparation.consumed()
        }
        clearQuietNonSafetyRecoveryIfIdle(reason: "prepare_brew")
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .brewWait(tracker: brewPreparation, profileId: profileId, temperatureC: targetC)
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "预热进行中或目标温度无效 / Preheat already active or invalid target"
                : "无法写入预热安全标记 / Failed to persist preheat recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        let baselineSerial = bridgeIdleSerial
        recoveryAfterBrewWaitIdleSerial = baselineSerial
        traceStore?.record(kind: "coffee.preheat.start", fields: ["targetC": String(targetC)])
        coffeeSession.setBrewWait(
            celsius: targetC,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.brewPreparation.permitsWrite(token: token, requestedTargetC: targetC)
                    && self.machineWriteRecovery.owns(owner)
                    && !self.manualShotActive
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .brewWait(tracker: self.brewPreparation, sampleSerial: baselineSerial)
                )
                if outcome == .waiting {
                    if self.manualShotActive {
                        self.consumeActivePreheatForPassiveShot(currentAddress: address)
                        self.notifyStateChanged()
                        return
                    }
                    self.watchdogDeadlines.append(
                        WatchdogDeadline(dueAtMs: self.clock() + BrewPreparationWatchdog.timeoutMs) { [weak self] in
                            guard let self else { return }
                            let expiry = BrewPreparationWatchdog.expire(
                                tracker: self.brewPreparation,
                                token: token,
                                beforeCancel: {
                                    self.coffeeSession.state == .ready
                                        && self.coffeeSession.address == address
                                        && !self.manualShotActive
                                        && (self.brewPreparation.state == .ready || self.machineWriteRecovery.owns(owner))
                                },
                                authorizationFailure: "Preheat watchdog cancel unauthorized",
                                requestCancel: {
                                    self.cancelPreheat()
                                }
                            )
                            if let expiry {
                                self.traceStore?.record(kind: "coffee.preheat.watchdog", fields: [
                                    "outcome": expiry.outcome.rawValue,
                                    "blocked": expiry.blocked ?? "none",
                                ])
                                switch expiry.outcome {
                                case .cancelRequested:
                                    self.setLastMessage("预热超过 10 分钟，已自动请求取消预热 / Preheat timed out (10m); cancel requested")
                                case .cancelBlocked:
                                    self.setLastMessage("预热超时且无法自动取消，请检查机器状态 / Preheat timed out and could not be cancelled automatically")
                                }
                            }
                        }
                    )
                } else if outcome == .failed {
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.brewPreparation.consumed()
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func cancelPreheat() -> String? {
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard !manualShotActive else {
            return "Physical lever extraction is active"
        }
        let cancelBlock = PreheatGate.cancelBlock(
            coffeeState: coffeeSession.state,
            frame: lastCoffeeFrame,
            receivedAtMs: lastCoffeeAtMs,
            nowMs: clock(),
            shotState: extractionController.state,
            unresolvedShot: shotRecovery.pending
        )
        if let cancelBlock {
            return cancelBlock.rawValue
        }
        guard let token = brewPreparation.beginCancel() else {
            return "No active preheat to cancel"
        }
        let owner: RecoveryOwnership?
        if machineWriteRecovery.kind == .brewWait {
            owner = machineWriteRecovery.captureOwnership()
        } else if machineWriteRecovery.arm(kind: .brewWait, address: address) {
            owner = machineWriteRecovery.captureOwnership()
        } else {
            brewPreparation.consumed()
            return "Failed to persist cancel preheat marker"
        }

        coffeeSession.setBrewWait(
            celsius: 0,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.brewPreparation.permitsCancelWrite(token: token, manualShotActive: self.manualShotActive)
                    && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                _ = self.brewPreparation.cancelled(token: token, result: result)
                if result.isSuccess {
                    if let owner {
                        _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    }
                    self.brewPreparation.consumed()
                    self.restoredMachineWriteOrphan = false
                } else if Self.didDefinitelyNotExecute(result) {
                    if let owner {
                        _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    }
                    self.brewPreparation.consumed()
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func enterSleep(cancelPreheatFirst: Bool, allowSilentRecoveryClear: Bool = true) -> String? {
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "Unresolved shot blocks sleep"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "Active extraction blocks sleep"
        }
        if brewPreparation.active {
            guard cancelPreheatFirst else {
                return "Preheat active blocks sleep"
            }
            guard let token = brewPreparation.beginCancel() else {
                return "Unable to cancel preheat before sleep"
            }
            let owner: RecoveryOwnership?
            if machineWriteRecovery.kind == .brewWait {
                owner = machineWriteRecovery.captureOwnership()
            } else if machineWriteRecovery.arm(kind: .brewWait, address: address) {
                owner = machineWriteRecovery.captureOwnership()
            } else {
                brewPreparation.consumed()
                return "Failed to persist cancel preheat marker"
            }
            coffeeSession.setBrewWait(
                celsius: 0,
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return self.brewPreparation.permitsCancelWrite(token: token, manualShotActive: self.manualShotActive)
                        && (owner == nil || self.machineWriteRecovery.owns(owner))
                },
                callback: { [weak self] result in
                    guard let self else { return }
                    _ = self.brewPreparation.cancelled(token: token, result: result)
                    if result.isSuccess {
                        guard !self.shotRecovery.pending,
                              !self.manualShotActive,
                              owner == nil || self.machineWriteRecovery.owns(owner) else {
                            self.setLastMessage("Sleep aborted because recovery state changed")
                            return
                        }
                        if let owner {
                            _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                        }
                        self.brewPreparation.consumed()
                        self.restoredMachineWriteOrphan = false
                        if let sleepErr = self.dispatchSleepNow(address: address, allowSilentRecoveryClear: allowSilentRecoveryClear) {
                            self.setLastMessage(sleepErr)
                        }
                    } else if Self.didDefinitelyNotExecute(result) {
                        if let owner {
                            _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                        }
                        self.brewPreparation.consumed()
                        self.setLastMessage(Self.failureDescription(result))
                    } else {
                        self.setLastMessage("Cancel preheat outcome unknown before sleep")
                    }
                }
            )
            return nil
        }
        return dispatchSleepNow(address: address, allowSilentRecoveryClear: allowSilentRecoveryClear)
    }

    private func dispatchSleepNow(address: String, allowSilentRecoveryClear: Bool) -> String? {
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "Unresolved shot blocks sleep"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "Active extraction blocks sleep"
        }
        guard !brewPreparation.active, brewPreparation.state != .unknown else {
            return "Preheat state blocks sleep"
        }
        // #375: Enforce strict in-flight exclusion for sleep & all sibling trackers BEFORE any quiet clear.
        guard !MachineRecoveryActivity.isBusy(sleepNowTracker.state) else {
            return "Sleep command already pending"
        }
        guard !MachineRecoveryActivity.isBusy(settingsTracker.state),
              !MachineRecoveryActivity.isBusy(cupResetTracker.state),
              !MachineRecoveryActivity.isBusy(sleepScheduleTracker.state),
              !isAnyControlWriteInFlight() else {
            return "Previous write is awaiting readback; please wait"
        }
        if allowSilentRecoveryClear {
            guard !hasBlockingMachineWriteRecovery else {
                return "Unresolved write blocks sleep"
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "enter_sleep_now")
        } else {
            // Remote MCP conservative gate: NEVER clear idle residual recovery records.
            guard !hasRawUnconfirmedMachineWriteState() else {
                return "Unresolved write blocks sleep"
            }
        }
        guard !machineWriteRecovery.pending else {
            return "Unresolved write blocks sleep"
        }
        let baselineSerial = bridgeIdleSerial
        recoveryAfterSleepSerial = baselineSerial
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .sleep(tracker: sleepNowTracker, sampleSerial: baselineSerial)
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "Sleep command already pending"
                : "Failed to persist sleep recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        activeSleepNowRecoveryOwner = owner
        coffeeSession.enterSleep(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.sleepNowTracker.permitsWrite(token: token)
                    && self.machineWriteRecovery.owns(owner)
                    && !self.manualShotActive
                    && !self.isShotUnsettled(self.currentEffectiveShotState())
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .sleep(tracker: self.sleepNowTracker, sampleSerial: baselineSerial)
                )
                if outcome == .waiting {
                    self.writeWatchdog.awaitReadback(token: token, request: .sleep(self.sleepNowTracker)) { [weak self] _ in
                        self?.setLastMessage("Sleep status readback timed out")
                    }
                } else if outcome == .failed {
                    self.activeSleepNowRecoveryOwner = nil
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func tareScale() -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard scaleControl.ready, scaleControl.capabilities.tare, let originalAddress = scaleSession.address else {
            return "电子秤未就绪或不支持硬件去皮 / Scale not ready or tare unsupported"
        }
        let expectedGen = scaleSession.generation
        guard StandaloneTareDispatchPermit.allows(
            originalAddress: originalAddress,
            currentAddress: scaleSession.address,
            sameHub: true,
            ready: scaleControl.ready,
            manualShot: manualShotActive,
            shotState: currentEffectiveShotState()
        ) else {
            return "当前萃取状态下禁止独立去皮 / Standalone scale tare blocked during extraction"
        }
        scaleControl.tare(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return !self.isShutDown
                    && !self.shutdownInFlight
                    && self.scaleSession.generation == expectedGen
                    && StandaloneTareDispatchPermit.allows(
                        originalAddress: originalAddress,
                        currentAddress: self.scaleSession.address,
                        sameHub: true,
                        ready: self.scaleControl.ready,
                        manualShot: self.manualShotActive,
                        shotState: self.currentEffectiveShotState()
                    )
            },
            done: { [weak self] result in
                switch result {
                case .failed(let reason), .rejectedBeforeDispatch(let reason), .cancelled(let reason):
                    self?.setLastMessage(reason)
                case .unknown(let reason):
                    self?.setLastMessage(reason)
                case .succeeded:
                    self?.scaleEpoch += 1
                }
            }
        )
        return nil
    }

    /// Explicit user-triggered `0x01` refresh of settings (and optionally weekly sleep schedule).
    public func refreshMachineSettings(requireSleepSchedule: Bool = false) async -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        guard !shotRecovery.pending, manualSafetyKey == nil, !manualShotActive, !hasBlockingMachineWriteRecovery, !isAnyControlWriteInFlight() else {
            return "当前有操作正在进行，请稍候再同步 / Operation active; wait before refreshing settings"
        }
        let result = await runPreWriteStaleRefresh(
            address: address,
            settingName: requireSleepSchedule ? "manual_sleep_schedule" : "manual_settings",
            requireSleepSchedule: requireSleepSchedule
        )
        return result.isSuccess ? nil : "同步设置失败：\(Self.failureDescription(result))"
    }

    /// Explicit user recovery for an `.unknown` boiler/setting or weekly sleep schedule write via one bounded `0x01` sync.
    /// Never replays the control write.
    public func resyncUnknownMachineWrite() async -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        guard !shotRecovery.pending else {
            return "存在未确认的萃取记录 / Unresolved shot blocks resync"
        }
        if settingsTracker.state == .unknown,
           let token = settingsTracker.boilerRecoveryToken(),
           coffeeSession.canRefreshUnknownBoilerSettings {
            coffeeSession.refreshUnknownBoilerSettings(
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return self.settingsTracker.permitsBoilerRecovery(token: token)
                        && self.coffeeSession.state == .ready
                        && !self.shotRecovery.pending
                },
                outcome: { [weak self] attempt, result in
                    self?.traceStore?.record(kind: "coffee.setting.refresh", fields: [
                        "phase": "manual_unknown_resync",
                        "attempt": String(attempt),
                        "result": Self.gattResultLabel(result),
                    ])
                }
            )
            return nil
        }
        if sleepScheduleTracker.state == .unknown,
           let token = sleepScheduleTracker.readbackRecoveryToken(),
           coffeeSession.canRefreshUnknownSleepSchedule {
            coffeeSession.refreshUnknownSleepSchedule(
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return self.sleepScheduleTracker.permitsReadbackRecovery(token: token)
                        && self.coffeeSession.state == .ready
                        && !self.shotRecovery.pending
                },
                outcome: { [weak self] attempt, result in
                    self?.traceStore?.record(kind: "coffee.schedule.refresh", fields: [
                        "phase": "manual_unknown_resync",
                        "attempt": String(attempt),
                        "result": Self.gattResultLabel(result),
                    ])
                }
            )
            return nil
        }
        return "当前没有可重新同步的未知写操作 / No eligible unknown write to resync"
    }

    private func runPreWriteStaleRefresh(
        address: String,
        settingName: String,
        requireSleepSchedule: Bool
    ) async -> GattOperationResult {
        let startGen = coffeeSession.generation
        let startShutdownSeq = shutdownSequence
        staleSettingRefreshInFlight = true
        traceStore?.record(kind: "coffee.setting.refresh", fields: [
            "phase": "stale_pre_write_start",
            "setting": settingName,
            "requireSchedule": String(requireSleepSchedule),
        ])
        let refreshResult: GattOperationResult = await withCheckedContinuation { continuation in
            var resumed = false
            coffeeSession.refreshStaleSettings(
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    let permitted = !self.isShutDown
                        && !self.shutdownInFlight
                        && self.shutdownSequence == startShutdownSeq
                        && self.coffeeSession.generation == startGen
                        && self.coffeeSession.address == address
                        && self.coffeeSession.state == .ready
                        && !self.shotRecovery.pending
                        && !self.manualShotActive
                        && !self.hasBlockingMachineWriteRecovery
                        && self.brewPreparation.state != .waitingTemp
                    if permitted {
                        self.noteSettingsReadbackGap(atMs: self.clock())
                    }
                    return permitted
                },
                forceFreshReadback: true,
                requireSleepSchedule: requireSleepSchedule,
                done: { result in
                    guard !resumed else { return }
                    resumed = true
                    continuation.resume(returning: result)
                }
            )
        }
        staleSettingRefreshInFlight = false
        traceStore?.record(kind: "coffee.setting.refresh", fields: [
            "phase": "stale_pre_write_done",
            "setting": settingName,
            "requireSchedule": String(requireSleepSchedule),
            "result": Self.gattResultLabel(refreshResult),
        ])
        return refreshResult
    }

    // MARK: - Rapid Boiler Temperature Coalescing & Background Settings Refresh

    /// Enqueues a target brew/steam boiler temperature through `BoilerTargetSteps`, coalescing
    /// rapid unsent taps into a single follow-up write without replaying any dispatched BLE write.
    public func queueBoilerTemperatureTarget(boiler: BoilerTargetSteps.Boiler, targetC: Int) async -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "存在未确认的萃取记录，请先核对恢复 / Unresolved shot blocks setting writes"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "萃取进行中，暂不可调温 / Extraction active blocks temperature writes"
        }
        if let unknownKind = computeGenuineUnknownWriteKind() {
            return "存在未确认的写入结果，请先核对设备状态并确认 / Unresolved \(unknownKind.rawValue) write requires confirmation first"
        }
        if (hasBlockingMachineWriteRecovery && machineWriteRecovery.kind != .setting)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || brewPreparation.state == .writing
            || brewPreparation.state == .waitingTemp
            || brewPreparation.state == .cancelling {
            return "上一条设置正在等待设备回读，请稍候 / Previous write is awaiting readback; please wait"
        }
        // #375: Active in-flight ordinary (non-temperature) setting write MUST block concurrent temperature writes,
        // while an active temperature write allows rapid ±1°C coalescing in `boilerTargetSteps`.
        if MachineRecoveryActivity.isBusy(settingsTracker.state),
           !SettingsReadbackPolicy.isTemperature(settingsTracker.change) {
            return "上一条设置正在等待设备回读，请稍候 / Previous write is awaiting readback; please wait"
        }
        guard boiler.limits.contains(targetC) else {
            return "目标温度超出合法范围 / Target temperature out of range"
        }
        boilerTargetSteps.sessionChanged(coffeeSession.generation)
        if !MachineRecoveryActivity.isBusy(settingsTracker.state) {
            clearQuietNonSafetyRecoveryIfIdle(reason: "submit_setting")
        }
        guard !boilerTargetSteps.needsReadback(state: settingsTracker.state) else {
            return "存在未确认的温度写入，请先重新同步或确认状态 / Unconfirmed temperature write requires readback"
        }
        guard boilerTargetSteps.setTarget(boiler: boiler, value: targetC) else {
            return "目标温度无效 / Invalid boiler target"
        }
        notifyStateChanged()
        return await drainBoilerTargetStepsIfIdle()
    }

    @discardableResult
    private func drainBoilerTargetStepsIfIdle() async -> String? {
        guard !isShutDown && !shutdownInFlight,
              coffeeSession.state == .ready,
              !shotRecovery.pending,
              manualSafetyKey == nil,
              !manualShotActive,
              !staleSettingRefreshInFlight,
              !autoRefreshInFlight,
              boilerTargetSteps.inFlight == nil,
              !isAnyControlWriteInFlight(),
              !hasBlockingMachineWriteRecovery else {
            return nil
        }
        while let nextReq = boilerTargetSteps.next() {
            let change = nextReq.boiler.change(value: nextReq.value)
            // Skip redundant BLE writes if the machine already reads back this exact value.
            if let currentSettings = coffeeSession.lastSettings, change.matches(currentSettings) {
                boilerTargetSteps.observe(change: change, state: .confirmed)
                notifyStateChanged()
                continue
            }
            let err = await writeSetting(change)
            if let err {
                boilerTargetSteps.stop(.failed)
                notifyStateChanged()
                return err
            }
            notifyStateChanged()
            return nil
        }
        return nil
    }

    private func noteSettingsReadbackGap(atMs: Int64) {
        if coffeeSession.state == .ready, case .idle = lastCoffeeFrame {
            settingsReadbackGapAtMs = atMs
        }
    }

    private func isWithinSettingsReadbackIdleGap(nowMs: Int64) -> Bool {
        guard coffeeSession.state == .ready,
              case .idle(let idle) = lastCoffeeFrame,
              idle.sleepStateRaw == 0,
              CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits) else {
            return false
        }
        guard let gapAt = settingsReadbackGapAtMs, let coffeeAt = lastCoffeeAtMs else {
            return false
        }
        return nowMs >= gapAt && nowMs - gapAt <= 4_000
            && nowMs >= coffeeAt && nowMs - coffeeAt <= 5_000
    }

    private func canDeferStartAcrossReadbackGap(temperatureC: Int, nowMs: Int64) -> Bool {
        guard isWithinSettingsReadbackIdleGap(nowMs: nowMs),
              let settings = coffeeSession.lastSettings,
              brewPreparation.state == .idle || brewPreparation.state == .ready,
              case .idle(let idle) = lastCoffeeFrame else {
            return false
        }
        if settings.studioMode {
            let corrected = BrewTemperaturePolicy.correctedTemperature(
                rawHundredthsC: idle.brewTemperatureHundredthsC,
                compensationTenthsC: settings.brewCompensationTenthsC
            )
            guard BrewTemperaturePolicy.isAtTarget(
                correctedHundredthsC: corrected,
                targetC: temperatureC
            ) else {
                return false
            }
        }
        return true
    }

    private func checkPendingIdleFreshStartTimeout(nowMs: Int64) {
        guard let pending = pendingIdleFreshStart else { return }
        if coffeeSession.generation != pending.generation || coffeeSession.state != .ready {
            pendingIdleFreshStart = nil
            notifyStateChanged()
            return
        }
        if nowMs >= pending.deadlineMs {
            pendingIdleFreshStart = nil
            let kindLabel: String
            switch pending.kind {
            case .single: kindLabel = "single"
            case .advanced: kindLabel = "advanced"
            }
            traceStore?.record(kind: "coffee.start.blocked", fields: [
                "kind": kindLabel,
                "curveId": pending.curveId,
                "reason": "deferred_readback_gap_timeout",
            ])
            setLastMessage(Self.gateBlockMessage(.idleNotFresh))
        }
    }

    private func resumePendingIdleFreshStart() async {
        guard let pending = pendingIdleFreshStart else { return }
        pendingIdleFreshStart = nil
        guard coffeeSession.generation == pending.generation, coffeeSession.state == .ready else {
            notifyStateChanged()
            return
        }
        let err: String?
        switch pending.kind {
        case .single(let profile, let predictiveStop):
            err = await startExtraction(profile: profile, predictiveStop: predictiveStop)
        case .advanced(let document, let overrideHg):
            err = await startAdvancedExtraction(
                document: document,
                finalTargetWeightOverrideHundredthsGram: overrideHg
            )
        }
        if let err {
            setLastMessage(err)
        } else {
            notifyStateChanged()
        }
    }

    private func maybeTriggerProactiveSettingsRefresh(nowMs: Int64) {
        let safe = !isShutDown
            && !shutdownInFlight
            && coffeeSession.state == .ready
            && isFreshAwakeIdle(nowMs: nowMs)
            && !hasBlockingAlarmNow(nowMs: nowMs)
            && !isShotUnsettled(currentEffectiveShotState())
            && activeSequence == nil
            && !manualShotActive
            && pendingIdleFreshStart == nil
            && !shotRecovery.pending
            && manualSafetyKey == nil
            && !hasBlockingMachineWriteRecovery
            && !isAnyControlWriteInFlight()
            && !autoRefreshInFlight
            && !boilerTargetSteps.active
            && coffeeSession.canRefreshStaleSettings
            && autoSettingsRefresh.shouldProactivelyRefresh(
                settingsObservedAtMs: coffeeSession.settingsObservedAtMs,
                nowMs: nowMs
            )

        guard autoSettingsRefresh.claim(
            generation: coffeeSession.generation,
            observationSerial: coffeeSession.settingsSerial,
            nowMs: nowMs,
            safe: safe
        ) else {
            return
        }

        let startGen = coffeeSession.generation
        let startShutdownSeq = shutdownSequence
        let targetAddr = coffeeSession.address
        autoRefreshInFlight = true
        traceStore?.record(kind: "coffee.setting.refresh", fields: [
            "phase": "proactive_background_start",
        ])
        coffeeSession.refreshStaleSettings(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                let permitted = !self.isShutDown
                    && !self.shutdownInFlight
                    && self.shutdownSequence == startShutdownSeq
                    && self.coffeeSession.generation == startGen
                    && self.coffeeSession.address == targetAddr
                    && self.coffeeSession.state == .ready
                    && !self.shotRecovery.pending
                    && !self.manualShotActive
                    && !self.hasBlockingMachineWriteRecovery
                    && !self.isAnyControlWriteInFlight()
                    && self.pendingIdleFreshStart == nil
                if permitted {
                    self.noteSettingsReadbackGap(atMs: self.clock())
                }
                return permitted
            },
            forceFreshReadback: true,
            requireSleepSchedule: false,
            done: { [weak self] result in
                guard let self else { return }
                self.autoRefreshInFlight = false
                self.traceStore?.record(kind: "coffee.setting.refresh", fields: [
                    "phase": "proactive_background_done",
                    "result": Self.gattResultLabel(result),
                ])
                self.notifyStateChanged()
            }
        )
    }

    public func writeSetting(_ change: MachineSettingChange) async -> String? {
        pendingIdleFreshStart = nil
        do {
            try change.validate()
        } catch {
            return error.localizedDescription
        }
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        let settingName = Self.settingLabel(change)
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            traceStore?.record(kind: "coffee.setting.failed", fields: [
                "setting": settingName,
                "reason": "shot_recovery_pending",
            ])
            return "存在未确认的萃取记录，请先核对恢复 / Unresolved shot blocks setting writes"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            traceStore?.record(kind: "coffee.setting.failed", fields: [
                "setting": settingName,
                "reason": "extraction_active",
            ])
            return "萃取进行中，暂不可修改机器设置 / Extraction active blocks setting writes"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            traceStore?.record(kind: "coffee.setting.failed", fields: [
                "setting": settingName,
                "reason": "coffee_not_ready",
            ])
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        guard MachineModeFirmwarePolicy.permits(change, firmware: coffeeSession.observedFirmware) else {
            traceStore?.record(kind: "coffee.setting.failed", fields: [
                "setting": settingName,
                "reason": "firmware_not_permitted",
            ])
            return "当前固件不支持该模式 / Current firmware does not permit this mode"
        }
        guard !staleSettingRefreshInFlight else {
            traceStore?.record(kind: "coffee.setting.failed", fields: [
                "setting": settingName,
                "reason": "stale_refresh_in_flight",
            ])
            return "正在同步机器设置，请稍候 / Settings refresh already in progress"
        }

        // Allow rapid ±1°C temperature changes during active WAITING_READBACK via `beginTemperature`
        // (keeping the durable `.setting` recovery marker armed with zero gap).
        // Strictly temperature-over-temperature ONLY: never allows non-temperature settings to bypass exclusion.
        let canSupersedeWaitingTemperature = SettingsReadbackPolicy.isTemperature(change)
            && SettingsReadbackPolicy.isTemperature(settingsTracker.change)
            && settingsTracker.state == .waitingReadback
            && machineWriteRecovery.kind == .setting
            && !restoredMachineWriteOrphan
            && machineWriteRecovery.owns(activeSettingRecoveryOwner)
            && !MachineRecoveryActivity.isBusy(cupResetTracker.state)
            && !MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            && !MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            && brewPreparation.state != .writing
            && brewPreparation.state != .waitingTemp
            && brewPreparation.state != .cancelling

        if !canSupersedeWaitingTemperature {
            if let unknownKind = computeGenuineUnknownWriteKind() {
                traceStore?.record(kind: "coffee.setting.failed", fields: [
                    "setting": settingName,
                    "reason": "unknown_write_\(unknownKind.rawValue)",
                ])
                return "存在未确认的写入结果，请先核对设备状态并确认 / Unresolved write requires confirmation first"
            }
            // #375: Enforce strict in-flight exclusion across ALL trackers BEFORE any quiet recovery clear.
            if MachineRecoveryActivity.isBusy(settingsTracker.state)
                || MachineRecoveryActivity.isBusy(cupResetTracker.state)
                || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
                || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
                || isAnyControlWriteInFlight()
                || hasBlockingMachineWriteRecovery {
                traceStore?.record(kind: "coffee.setting.failed", fields: [
                    "setting": settingName,
                    "reason": "write_in_flight_busy",
                ])
                return "上一条设置正在等待设备回读，请稍候 / Previous write is awaiting readback; please wait"
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "change_setting")
        }

        let needsSleepSchedule: Bool
        if case .sleepScheduleEnabled(true) = change {
            needsSleepSchedule = true
        } else {
            needsSleepSchedule = false
        }

        let now = clock()
        let settingsStale = coffeeSession.lastSettings != nil
            && !SettingsFreshness.isFresh(receivedAtMs: coffeeSession.settingsObservedAtMs, nowMs: now)
        let scheduleStale = needsSleepSchedule && !SleepScheduleFreshness.isFresh(
            first: coffeeSession.sleepFirst,
            firstAtMs: coffeeSession.sleepFirstAtMs,
            second: coffeeSession.sleepSecond,
            secondAtMs: coffeeSession.sleepSecondAtMs,
            nowMs: now
        )

        // Auto-refresh stale (>180s) 0x83 settings (and 0x83 0x40/0x80 for sleepScheduleEnabled(true))
        // via one bounded authenticated 0x01 time-sync before writing.
        if !canSupersedeWaitingTemperature && (settingsStale || scheduleStale) {
            let startGen = coffeeSession.generation
            let startShutdownSeq = shutdownSequence
            let refreshResult = await runPreWriteStaleRefresh(
                address: address,
                settingName: settingName,
                requireSleepSchedule: needsSleepSchedule
            )
            guard refreshResult.isSuccess else {
                let reason = Self.failureDescription(refreshResult)
                traceStore?.record(kind: "coffee.setting.failed", fields: [
                    "setting": settingName,
                    "reason": "stale_refresh_failed:\(reason)",
                ])
                return "设置已过期且自动刷新失败：\(reason) / Settings stale and refresh failed: \(reason)"
            }
            guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
                return "Bridge shut down"
            }
            guard coffeeSession.state == .ready,
                  coffeeSession.generation == startGen,
                  coffeeSession.address == address else {
                traceStore?.record(kind: "coffee.setting.failed", fields: [
                    "setting": settingName,
                    "reason": "connection_changed_during_refresh",
                ])
                return "刷新期间设备连接已变化 / Coffee machine connection changed during settings refresh"
            }
            guard !shotRecovery.pending, manualSafetyKey == nil, !manualShotActive else {
                return "存在未确认的萃取记录 / Unresolved shot blocks setting writes"
            }
            guard !hasBlockingMachineWriteRecovery, !isAnyControlWriteInFlight() else {
                return "上一条设置正在等待设备回读，请稍候 / Previous write is awaiting readback; please wait"
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "change_setting")
            guard MachineModeFirmwarePolicy.permits(change, firmware: coffeeSession.observedFirmware) else {
                return "当前固件不支持该模式 / Current firmware does not permit this mode"
            }
        }

        let baselineSerial = bridgeSettingsSerial
        recoveryAfterSettingsSerial = baselineSerial
        let token: UInt64
        let owner: RecoveryOwnership?
        let supersededPriorWaitingTemp: Bool

        if canSupersedeWaitingTemperature {
            guard let nextToken = settingsTracker.beginTemperature(change) else {
                return "上一条温度设置正在写入，请稍候 / Previous temperature write in flight; please wait"
            }
            coffeeSession.clearBoilerSettingsReadback()
            token = nextToken
            owner = activeSettingRecoveryOwner
            supersededPriorWaitingTemp = true
        } else {
            let registration = MachineWriteRegistration.begin(
                recovery: machineWriteRecovery,
                address: address,
                request: .setting(tracker: settingsTracker, change: change, sampleSerial: baselineSerial)
            )
            guard case .registered(let registeredToken) = registration else {
                let reason = registration == .busy ? "setting_write_busy" : "recovery_marker_persist_failed"
                traceStore?.record(kind: "coffee.setting.failed", fields: [
                    "setting": settingName,
                    "reason": reason,
                ])
                return registration == .busy
                    ? "上一条设置正在写入，请稍候 / Setting write already pending"
                    : "无法持久化设置安全标记 / Failed to persist setting recovery marker"
            }
            token = registeredToken
            owner = machineWriteRecovery.captureOwnership()
            activeSettingRecoveryOwner = owner
            supersededPriorWaitingTemp = false
        }

        traceStore?.record(kind: "coffee.setting.write", fields: [
            "setting": settingName,
            "phase": "enqueued",
            "supersededTemp": String(supersededPriorWaitingTemp),
        ])
        coffeeSession.writeSetting(
            change,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.settingsTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .setting(tracker: self.settingsTracker, sampleSerial: baselineSerial)
                )
                if outcome == .waiting {
                    self.traceStore?.record(kind: "coffee.setting.write", fields: [
                        "setting": settingName,
                        "phase": "written_waiting_readback",
                    ])
                    self.writeWatchdog.awaitReadback(token: token, request: .setting(self.settingsTracker)) { [weak self] _ in
                        guard let self else { return }
                        if self.boilerTargetSteps.active {
                            self.boilerTargetSteps.observe(change: change, state: self.settingsTracker.state)
                        }
                        self.traceStore?.record(kind: "coffee.setting.failed", fields: [
                            "setting": settingName,
                            "reason": "readback_timeout",
                        ])
                        self.setLastMessage("设置回读超时，请核对机器状态或点击重新同步 / Setting readback timed out")
                    }
                    if SettingsReadbackPolicy.supports(change) {
                        self.coffeeSession.refreshBoilerSettings(
                            beforeDispatch: { [weak self] in
                                guard let self else { return false }
                                let permitted = self.settingsTracker.permitsBoilerRefresh(token: token)
                                    && self.machineWriteRecovery.owns(owner)
                                    && self.coffeeSession.state == .ready
                                    && !self.shotRecovery.pending
                                if permitted {
                                    self.noteSettingsReadbackGap(atMs: self.clock())
                                }
                                return permitted
                            },
                            singleBoiler: false,
                            outcome: { [weak self] attempt, refreshResult in
                                guard let self else { return }
                                self.traceStore?.record(kind: "coffee.setting.refresh", fields: [
                                    "setting": settingName,
                                    "attempt": String(attempt),
                                    "result": Self.gattResultLabel(refreshResult),
                                ])
                            }
                        )
                    }
                } else if outcome == .failed {
                    if self.boilerTargetSteps.active {
                        self.boilerTargetSteps.observe(change: change, state: self.settingsTracker.state)
                    }
                    // Only clear durable recovery if no prior unconfirmed temperature write was superseded.
                    if !supersededPriorWaitingTemp {
                        _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    }
                    let reason = Self.failureDescription(result)
                    self.traceStore?.record(kind: "coffee.setting.failed", fields: [
                        "setting": settingName,
                        "reason": reason,
                    ])
                    self.setLastMessage(reason)
                } else if outcome == .unknown {
                    if self.boilerTargetSteps.active {
                        self.boilerTargetSteps.observe(change: change, state: self.settingsTracker.state)
                    }
                    self.traceStore?.record(kind: "coffee.setting.failed", fields: [
                        "setting": settingName,
                        "reason": "transport_unknown:\(Self.failureDescription(result))",
                    ])
                    self.notifyStateChanged()
                }
            }
        )
        return nil
    }

    public func writeWeeklySleepSchedule(expected: WeeklySleepSchedule, target: WeeklySleepSchedule) async -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "存在未确认的萃取记录，请先核对恢复 / Unresolved shot blocks schedule write"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "萃取进行中，暂不可修改睡眠计划 / Extraction active blocks schedule write"
        }
        if let unknownKind = computeGenuineUnknownWriteKind() {
            traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": "unknown_write_\(unknownKind.rawValue)"])
            return "存在未确认的写入结果，请先核对设备状态并确认 / Unresolved recovery state blocks schedule write"
        }
        if isAnyControlWriteInFlight() || hasBlockingMachineWriteRecovery {
            return "上一条指令正在等待设备回读，请稍候 / Previous machine write is awaiting readback; please wait"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        clearQuietNonSafetyRecoveryIfIdle(reason: "write_sleep_schedule")

        // Auto-refresh stale (>180s) weekly sleep schedule (0x83 0x40/0x80) before writing 0x09.
        if !SleepScheduleFreshness.isFresh(
            first: coffeeSession.sleepFirst,
            firstAtMs: coffeeSession.sleepFirstAtMs,
            second: coffeeSession.sleepSecond,
            secondAtMs: coffeeSession.sleepSecondAtMs,
            nowMs: clock()
        ) {
            let startGen = coffeeSession.generation
            let startShutdownSeq = shutdownSequence
            let refreshResult = await runPreWriteStaleRefresh(
                address: address,
                settingName: "weekly_sleep_schedule",
                requireSleepSchedule: true
            )
            guard refreshResult.isSuccess else {
                let reason = Self.failureDescription(refreshResult)
                traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": "stale_refresh_failed:\(reason)"])
                return "睡眠计划已过期且自动刷新失败：\(reason) / Sleep schedule stale and refresh failed: \(reason)"
            }
            guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq,
                  coffeeSession.state == .ready,
                  coffeeSession.generation == startGen,
                  coffeeSession.address == address else {
                return "刷新期间设备连接已变化 / Coffee machine connection changed during schedule refresh"
            }
            guard !shotRecovery.pending, manualSafetyKey == nil, !manualShotActive, !hasBlockingMachineWriteRecovery, !isAnyControlWriteInFlight() else {
                return "当前有其他操作正在进行 / Another operation is active"
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "write_sleep_schedule")
            if WeeklySleepSchedule.fromReadback(first: coffeeSession.sleepFirst, second: coffeeSession.sleepSecond)?.days != expected.days {
                return "机器上的定时睡眠计划已变更，请重新核对后再保存 / Machine sleep schedule changed; review and save again"
            }
        }

        let firstSerial = bridgeSleepFirstSerial
        let secondSerial = bridgeSleepSecondSerial
        recoveryAfterFirstSleepSerial = firstSerial
        recoveryAfterSecondSleepSerial = secondSerial
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .schedule(
                tracker: sleepScheduleTracker,
                target: target,
                firstSerial: firstSerial,
                secondSerial: secondSerial,
                first: coffeeSession.sleepFirst,
                second: coffeeSession.sleepSecond
            )
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "睡眠计划正在写入中 / Sleep schedule write already pending"
                : "无法持久化睡眠计划安全标记 / Failed to persist sleep schedule recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        activeSleepScheduleRecoveryOwner = owner
        traceStore?.record(kind: "coffee.schedule.write", fields: ["phase": "enqueued"])
        coffeeSession.writeSleepSchedule(
            target,
            expected: expected,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.sleepScheduleTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .schedule(
                        tracker: self.sleepScheduleTracker,
                        firstSerial: self.bridgeSleepFirstSerial,
                        secondSerial: self.bridgeSleepSecondSerial,
                        first: self.coffeeSession.sleepFirst,
                        second: self.coffeeSession.sleepSecond
                    )
                )
                if outcome == .waiting {
                    self.traceStore?.record(kind: "coffee.schedule.write", fields: ["phase": "written_waiting_readback"])
                    self.writeWatchdog.awaitReadback(token: token, request: .schedule(self.sleepScheduleTracker)) { [weak self] _ in
                        self?.traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": "readback_timeout"])
                        self?.setLastMessage("睡眠计划回读超时，请核对机器状态或点击重新同步 / Sleep schedule readback timed out")
                    }
                    self.coffeeSession.refreshSleepScheduleReadback(
                        beforeDispatch: { [weak self] in
                            guard let self else { return false }
                            return self.sleepScheduleTracker.permitsReadbackRefresh(token: token)
                                && self.machineWriteRecovery.owns(owner)
                                && self.coffeeSession.state == .ready
                                && !self.shotRecovery.pending
                        },
                        outcome: { [weak self] attempt, refreshResult in
                            self?.traceStore?.record(kind: "coffee.schedule.refresh", fields: [
                                "attempt": String(attempt),
                                "result": Self.gattResultLabel(refreshResult),
                            ])
                        }
                    )
                } else if outcome == .confirmed {
                    self.activeSleepScheduleRecoveryOwner = nil
                    self.coffeeSession.clearSleepScheduleReadback()
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                } else if outcome == .failed {
                    self.activeSleepScheduleRecoveryOwner = nil
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    let reason = Self.failureDescription(result)
                    self.traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": reason])
                    self.setLastMessage(reason)
                } else if outcome == .unknown {
                    self.traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": "transport_unknown:\(Self.failureDescription(result))"])
                }
            }
        )
        return nil
    }

    public func resetCupCount(expected: Int) async -> String? {
        guard !isShutDown && !shutdownInFlight else {
            return "Bridge shut down"
        }
        guard !shotRecovery.pending, manualSafetyKey == nil else {
            return "存在未确认的萃取记录，请先核对恢复 / Unresolved shot blocks cup reset"
        }
        guard !manualShotActive, !isShotUnsettled(currentEffectiveShotState()), activeSequence == nil else {
            return "萃取进行中，暂不可清零杯数 / Extraction active blocks cup reset"
        }
        if let unknownKind = computeGenuineUnknownWriteKind() {
            traceStore?.record(kind: "coffee.cup_reset.failed", fields: ["reason": "unknown_write_\(unknownKind.rawValue)"])
            return "存在未确认的写入结果，请先核对设备状态并确认 / Unresolved recovery state blocks cup reset"
        }
        if isAnyControlWriteInFlight() || hasBlockingMachineWriteRecovery {
            return "上一条指令正在等待设备回读，请稍候 / Previous machine write is awaiting readback; please wait"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "咖啡机未就绪 / Coffee machine not ready"
        }
        clearQuietNonSafetyRecoveryIfIdle(reason: "reset_cup_count")

        // Auto-refresh stale (>180s) 0x83 settings before sending 0x0A cup count reset.
        if coffeeSession.lastSettings != nil,
           !SettingsFreshness.isFresh(receivedAtMs: coffeeSession.settingsObservedAtMs, nowMs: clock()) {
            let startGen = coffeeSession.generation
            let startShutdownSeq = shutdownSequence
            let refreshResult = await runPreWriteStaleRefresh(
                address: address,
                settingName: "cup_reset",
                requireSleepSchedule: false
            )
            guard refreshResult.isSuccess else {
                let reason = Self.failureDescription(refreshResult)
                traceStore?.record(kind: "coffee.cup_reset.failed", fields: ["reason": "stale_refresh_failed:\(reason)"])
                return "设置已过期且自动刷新失败：\(reason) / Settings stale and refresh failed: \(reason)"
            }
            guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq,
                  coffeeSession.state == .ready,
                  coffeeSession.generation == startGen,
                  coffeeSession.address == address else {
                return "刷新期间设备连接已变化 / Coffee machine connection changed during refresh"
            }
            guard !shotRecovery.pending, manualSafetyKey == nil, !manualShotActive, !hasBlockingMachineWriteRecovery, !isAnyControlWriteInFlight() else {
                return "当前有其他操作正在进行 / Another operation is active"
            }
            clearQuietNonSafetyRecoveryIfIdle(reason: "reset_cup_count")
        }

        let baseSettings = bridgeSettingsSerial
        let baseIdle = bridgeIdleSerial
        recoveryAfterSettingsSerial = baseSettings
        recoveryAfterIdleSerial = baseIdle
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .cupReset(
                tracker: cupResetTracker,
                expectedCount: expected,
                settingsSerial: baseSettings,
                idleSerial: baseIdle
            )
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "杯数清零正在进行中 / Cup reset already pending"
                : "无法持久化杯数清零安全标记 / Failed to persist cup reset recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        activeCupResetRecoveryOwner = owner
        activeCupResetToken = token
        traceStore?.record(kind: "coffee.cup_reset.write", fields: ["phase": "enqueued", "expected": String(expected)])
        coffeeSession.resetCupCount(
            expectedCount: expected,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.cupResetTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .cupReset(
                        tracker: self.cupResetTracker,
                        settingsSerial: baseSettings,
                        idleSerial: baseIdle
                    )
                )
                if outcome == .waiting {
                    self.traceStore?.record(kind: "coffee.cup_reset.write", fields: ["phase": "written_waiting_zero"])
                    self.writeWatchdog.awaitReadback(token: token, request: .cupReset(self.cupResetTracker)) { [weak self] _ in
                        self?.traceStore?.record(kind: "coffee.cup_reset.failed", fields: ["reason": "readback_timeout"])
                        self?.setLastMessage("杯数清零回读超时，请核对机器当前杯数 / Cup reset readback timed out")
                    }
                } else if outcome == .failed {
                    self.activeCupResetRecoveryOwner = nil
                    self.activeCupResetToken = nil
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    let reason = Self.failureDescription(result)
                    self.traceStore?.record(kind: "coffee.cup_reset.failed", fields: ["reason": reason])
                    self.setLastMessage(reason)
                }
            }
        )
        return nil
    }

    public func acknowledgeUnknownOutcome() async -> String? {
        // Refuse to clear recovery while any active tracker or shot is still in-flight
        // (except retrying a failed durable clear after brewPreparation already reached .ready).
        let onlyBrewClearFailed = brewRecoveryClearFailed
            && brewPreparation.state == .ready
            && !MachineRecoveryActivity.isBusy(settingsTracker.state)
            && !MachineRecoveryActivity.isBusy(cupResetTracker.state)
            && !MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            && !MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
        if isShotUnsettled(extractionController.state)
            || activeSequence != nil
            || manualShotActive
            || standaloneTare.state == .writing
            || standaloneTare.state == .waitingZero
            || (isAnyControlWriteInFlight() && !onlyBrewClearFailed) {
            return "Operation still in progress; wait for completion or timeout"
        }

        let hasShotUnknown = extractionController.state == .outcomeUnknown
            || sequenceEndedAsUnknown
            || (restoredShotRecoveryOrphan && shotRecovery.pending)
            || (shotRecovery.pending && !activeShotOwnedByController)
            || manualSafetyKey != nil
        let hasWriteUnknown = computeRawUnconfirmedMachineWriteKind() != nil
        let hasTareUnknown = standaloneTare.state == .unknown

        guard hasShotUnknown || hasWriteUnknown || hasTareUnknown else {
            return "No unconfirmed outcome to clear"
        }

        let previousShotState = currentEffectiveShotState()
        let now = clock()
        if hasShotUnknown {
            // Manual confirmation of `.outcomeUnknown` strictly enforces matching device + connected `.ready`
            // + fresh (<=1500ms) `0x40` idle frame via `ShotRecoveryGate.clearBlock`. Active unsettled states
            // (`.starting`/`.running`/`.stopRequested`/preflight) were already rejected above, so map
            // `.outcomeUnknown` -> `.endedObserved` only for the gate's active-shot check.
            let gateShotState: ExtractionState = extractionController.state == .outcomeUnknown
                ? .endedObserved
                : extractionController.state
            if let block = ShotRecoveryGate.clearBlock(
                recovery: shotRecovery,
                address: coffeeSession.address,
                coffeeState: coffeeSession.state,
                frame: lastCoffeeFrame,
                receivedAtMs: lastCoffeeAtMs,
                nowMs: now,
                shot: gateShotState,
                manualShotActive: manualShotActive
            ) {
                return block.rawValue
            }
            if !shotRecovery.pending,
               let expectedAddr = activeShotAddress ?? lastCoffeeAddress,
               let currentAddr = coffeeSession.address,
               let expectedId = DeviceIdentity(parsing: expectedAddr),
               let currentId = DeviceIdentity(parsing: currentAddr),
               expectedId != currentId {
                return ShotRecoveryGate.Block.deviceMismatch.rawValue
            }
            if shotRecovery.pending {
                guard shotRecovery.clear() else {
                    return "Failed to clear shot recovery marker"
                }
            }
            activeShotRecoveryOwner = nil
            activeShotOwnedByController = false
            activeShotAddress = nil
            restoredShotRecoveryOrphan = false
            sequenceEndedAsUnknown = false
            sequenceTerminalReason = nil
            lastObservedStartSentAtMs = nil
            manualSafetyKey = nil
            if let hs = activeHotSwitch {
                hs.markEnded(stoppedEarly: true)
                lastFinishedHotSwitch = hs
                activeHotSwitch = nil
            }
            projectedHotSwitchFrame = nil
            startPermitBox.clearActiveAdvancedCurve()
            if extractionController.state == .outcomeUnknown {
                extractionController.machineIdle()
            }
        }

        // Clear durable machineWriteRecovery FIRST so a disk error leaves in-memory trackers & warning intact.
        var writeClearError: String?
        if machineWriteRecovery.pending {
            if !clearMachineWriteRecovery() {
                writeClearError = "Failed to clear machine write recovery marker"
            }
        } else {
            brewRecoveryClearFailed = false
        }

        if writeClearError == nil {
            if let token = settingsTracker.unknownAcknowledgementToken() {
                _ = settingsTracker.acknowledgeUnknown(token: token)
                coffeeSession.clearBoilerSettingsReadback()
                activeSettingRecoveryOwner = nil
            }
            boilerTargetSteps.acknowledgeCleared()
            if let token = cupResetTracker.unknownAcknowledgementToken() {
                _ = cupResetTracker.acknowledgeUnknown(token: token)
                coffeeSession.clearCupResetRefresh()
                activeCupResetRecoveryOwner = nil
                activeCupResetToken = nil
            }
            if let token = sleepNowTracker.unknownAcknowledgementToken() {
                _ = sleepNowTracker.acknowledgeUnknown(token: token)
                activeSleepNowRecoveryOwner = nil
            }
            if let token = sleepScheduleTracker.unknownAcknowledgementToken() {
                _ = sleepScheduleTracker.acknowledgeUnknown(token: token)
                coffeeSession.clearSleepScheduleReadback()
                activeSleepScheduleRecoveryOwner = nil
            }
            if brewPreparation.state == .unknown {
                brewPreparation.consumed()
            }
            brewWaitAppShotStarted = false
            brewWaitPassiveShotStarted = false
            passiveBrewWaitOwner = nil
            if hasTareUnknown {
                if standaloneTare.acknowledgeUnknown() {
                    traceStore?.record(kind: "scale.tare.acknowledged", fields: ["outcome": "cleared"])
                } else {
                    writeClearError = "Failed to clear scale tare recovery marker"
                }
            }
            restoredMachineWriteOrphan = false
            setLastMessage(nil)
        }

        if extractionController.state != lastShotState || previousShotState == .outcomeUnknown {
            lastShotState = extractionController.state
            await coordinator.updateExtractionState(extractionController.state, coffeeAddress: nil)
            if previousShotState == .outcomeUnknown {
                let settledActions = downlinkRecovery.onShotSettled(
                    generation: coffeeSession.generation,
                    nowMs: now,
                    coffeeState: coffeeSession.state,
                    isMachineAwakeIdle: isFreshAwakeIdle(nowMs: now),
                    isManualLeverActive: manualShotActive,
                    canProbeNow: coffeeSession.canProbeDownlink
                )
                await executeDownlinkActions(settledActions)
            }
        }

        return writeClearError
    }

    // MARK: - Offline Unconfirmed Reminder Dismissal (#367) & Quiet Non-Safety Recovery (#371/#375)

    private func userDismissTarget() -> MachineWriteAutoClearPolicy.Target {
        MachineWriteAutoClearPolicy.evaluateUserDismiss(
            MachineWriteAutoClearPolicy.UserDismissFacts(
                recoveryKind: machineWriteRecovery.kind,
                manualSafetyPending: manualSafetyKey != nil,
                opaqueV2RecoveryFence: false,
                splitOwned: false,
                shotActive: isShotUnsettled(currentEffectiveShotState()) || activeSequence != nil || shotRecovery.pending || manualShotActive,
                brewWaitConsumedByActiveShot: brewWaitConsumedByActiveShot,
                brewState: brewPreparation.state,
                settingsState: settingsTracker.state,
                cupResetState: cupResetTracker.state,
                scheduleState: sleepScheduleTracker.state,
                sleepNowState: sleepNowTracker.state
            )
        )
    }

    public var canDismissUnconfirmedWriteReminder: Bool {
        userDismissTarget() != .none
    }

    /// Explicit user dismissal from the Dynamic Island popover, Home recovery banner, or Device Hub.
    /// Works both online and offline (or after switching machines) and NEVER emits any BLE control write.
    @discardableResult
    public func dismissUnconfirmedWriteReminder() -> Bool {
        let target = userDismissTarget()
        guard target != .none else { return false }
        return applyMachineWriteClearTarget(target, logTagSuffix: "user_cleared")
    }

    /// Silently supersedes a residual (non-in-flight) quiet non-safety recovery record or `.unknown`
    /// in-memory tracker (`.setting`, `.cupReset`, `.sleepSchedule`, `.sleepNow`) when the user
    /// initiates a new local action or switches coffee machines.
    /// NEVER clears safety-critical records (`shotRecovery`, `.brewWait`, corrupt `.unknown`),
    /// NEVER disturbs an active in-flight write (#375), and NEVER replays any BLE write command.
    private func clearQuietNonSafetyRecoveryIfIdle(reason: String) {
        let kind = machineWriteRecovery.kind
        if let kind, !MachineRecoveryWarningPolicy.isQuietNonSafety(kind) {
            return
        }
        if ongoingMachineWrite
            || MachineRecoveryActivity.isBusy(settingsTracker.state)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || interPourPreheatInFlight
            || interPourCancelInFlight
            || staleSettingRefreshInFlight
            || recoveryReadbackRefreshInFlight {
            return
        }
        var clearedSomething = false
        var prefix = "machine_write"
        if let kind, MachineRecoveryWarningPolicy.isQuietNonSafety(kind) {
            guard clearMachineWriteRecovery() else { return }
            clearedSomething = true
            restoredMachineWriteOrphan = false
            switch kind {
            case .setting: prefix = "settings"
            case .cupReset: prefix = "cups"
            case .sleepSchedule: prefix = "sleep_schedule"
            case .sleepNow: prefix = "sleep"
            default: prefix = "machine_write"
            }
        }
        if settingsTracker.state == .unknown, let token = settingsTracker.unknownAcknowledgementToken() {
            if settingsTracker.acknowledgeUnknown(token: token) {
                clearedSomething = true
                if prefix == "machine_write" { prefix = "settings" }
            }
            coffeeSession.clearBoilerSettingsReadback()
            activeSettingRecoveryOwner = nil
            boilerTargetSteps.acknowledgeCleared()
        }
        if cupResetTracker.state == .unknown, let token = cupResetTracker.unknownAcknowledgementToken() {
            if cupResetTracker.acknowledgeUnknown(token: token) {
                clearedSomething = true
                if prefix == "machine_write" { prefix = "cups" }
            }
            coffeeSession.clearCupResetRefresh()
            activeCupResetRecoveryOwner = nil
            activeCupResetToken = nil
        }
        if sleepScheduleTracker.state == .unknown, let token = sleepScheduleTracker.unknownAcknowledgementToken() {
            if sleepScheduleTracker.acknowledgeUnknown(token: token) {
                clearedSomething = true
                if prefix == "machine_write" { prefix = "sleep_schedule" }
            }
            coffeeSession.clearSleepScheduleReadback()
            activeSleepScheduleRecoveryOwner = nil
        }
        if sleepNowTracker.state == .unknown, let token = sleepNowTracker.unknownAcknowledgementToken() {
            if sleepNowTracker.acknowledgeUnknown(token: token) {
                clearedSomething = true
                if prefix == "machine_write" { prefix = "sleep" }
            }
            activeSleepNowRecoveryOwner = nil
        }
        if clearedSomething {
            traceStore?.record(kind: "\(prefix).recovery_quiet_superseded", fields: [
                "reason": reason,
                "coffeeState": coffeeSession.state.rawValue,
            ])
            notifyStateChanged()
        }
    }

    @discardableResult
    private func applyMachineWriteClearTarget(
        _ target: MachineWriteAutoClearPolicy.Target,
        logTagSuffix: String
    ) -> Bool {
        let prefix: String
        switch target {
        case .none:
            return false
        case .brewWaitRecord:
            guard clearMachineWriteRecovery() else { return false }
            restoredMachineWriteOrphan = false
            brewWaitAppShotStarted = false
            brewWaitPassiveShotStarted = false
            passiveBrewWaitOwner = nil
            if brewPreparation.state == .unknown || brewPreparation.state == .failed {
                brewPreparation.consumed()
            }
            prefix = "brew_wait"
        case .brewPreparationMemoryOnly:
            brewPreparation.consumed()
            brewWaitAppShotStarted = false
            brewWaitPassiveShotStarted = false
            passiveBrewWaitOwner = nil
            prefix = "brew_wait"
        case .sleepNowRecord:
            guard clearMachineWriteRecovery() else { return false }
            restoredMachineWriteOrphan = false
            if let token = sleepNowTracker.unknownAcknowledgementToken() {
                _ = sleepNowTracker.acknowledgeUnknown(token: token)
            }
            activeSleepNowRecoveryOwner = nil
            prefix = "sleep"
        case .sleepNowMemoryOnly:
            if let token = sleepNowTracker.unknownAcknowledgementToken() {
                _ = sleepNowTracker.acknowledgeUnknown(token: token)
            }
            activeSleepNowRecoveryOwner = nil
            prefix = "sleep"
        case .settingRecord:
            guard clearMachineWriteRecovery() else { return false }
            restoredMachineWriteOrphan = false
            if let token = settingsTracker.unknownAcknowledgementToken() {
                _ = settingsTracker.acknowledgeUnknown(token: token)
            }
            coffeeSession.clearBoilerSettingsReadback()
            activeSettingRecoveryOwner = nil
            boilerTargetSteps.acknowledgeCleared()
            prefix = "settings"
        case .settingMemoryOnly:
            if let token = settingsTracker.unknownAcknowledgementToken() {
                _ = settingsTracker.acknowledgeUnknown(token: token)
            }
            coffeeSession.clearBoilerSettingsReadback()
            activeSettingRecoveryOwner = nil
            boilerTargetSteps.acknowledgeCleared()
            prefix = "settings"
        case .cupResetRecord:
            guard clearMachineWriteRecovery() else { return false }
            restoredMachineWriteOrphan = false
            if let token = cupResetTracker.unknownAcknowledgementToken() {
                _ = cupResetTracker.acknowledgeUnknown(token: token)
            }
            coffeeSession.clearCupResetRefresh()
            activeCupResetRecoveryOwner = nil
            activeCupResetToken = nil
            prefix = "cups"
        case .sleepScheduleRecord:
            guard clearMachineWriteRecovery() else { return false }
            restoredMachineWriteOrphan = false
            if let token = sleepScheduleTracker.unknownAcknowledgementToken() {
                _ = sleepScheduleTracker.acknowledgeUnknown(token: token)
            }
            coffeeSession.clearSleepScheduleReadback()
            activeSleepScheduleRecoveryOwner = nil
            prefix = "sleep_schedule"
        }
        traceStore?.record(kind: "\(prefix).\(logTagSuffix)", fields: [
            "coffeeState": coffeeSession.state.rawValue,
        ])
        notifyStateChanged()
        return true
    }

    // MARK: - Same-Device Auto-Clear & Bounded Read-Only 0x01 Recovery Refresh (#370)

    private func hasFreshSettingsForAutoClear(nowMs: Int64) -> Bool {
        coffeeSession.lastSettings != nil
            && bridgeSettingsSerial > recoveryAfterSettingsSerial
            && SettingsFreshness.isFresh(receivedAtMs: coffeeSession.settingsObservedAtMs, nowMs: nowMs)
    }

    private func hasFreshCupPairForAutoClear() -> Bool {
        guard let settingsCount = coffeeSession.lastSettings?.cupCount,
              let idleCount = coffeeSession.lastIdle?.cupCount,
              settingsCount == idleCount else {
            return false
        }
        return bridgeSettingsSerial > recoveryAfterSettingsSerial
            && bridgeIdleSerial > recoveryAfterIdleSerial
    }

    private func hasFreshSchedulePairForAutoClear(nowMs: Int64) -> Bool {
        SleepScheduleFreshness.hasLiveReadbackPair(
            first: coffeeSession.sleepFirst,
            firstAtMs: coffeeSession.sleepFirstAtMs,
            second: coffeeSession.sleepSecond,
            secondAtMs: coffeeSession.sleepSecondAtMs,
            nowMs: nowMs
        )
            && bridgeSleepFirstSerial > recoveryAfterFirstSleepSerial
            && bridgeSleepSecondSerial > recoveryAfterSecondSleepSerial
    }

    private func tryAutoClearMachineWriteRecovery(frame: HoyiMessage, receivedAtMs: Int64) {
        let liveFrame: MachineWriteAutoClearPolicy.LiveStatusFrame
        switch frame {
        case .idle(let idle):
            if idle.sleepStateRaw == 0 && CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits) {
                liveFrame = .idleAwakeClear
            } else if idle.sleepStateRaw == 1 {
                liveFrame = .idleAsleep
            } else {
                liveFrame = .idleOther
            }
        case .extraction(let ext):
            guard let classified = MachineWriteAutoClearPolicy.classifyExtractionFrame(
                valveOpen: ext.valveOpen,
                brewWait: ext.brewWait
            ) else {
                return
            }
            liveFrame = classified
        case .settings:
            liveFrame = .settings
        case .sleepPart:
            liveFrame = .sleepPart
        }

        let now = max(clock(), receivedAtMs)
        let frameFresh: Bool
        switch liveFrame {
        case .settings:
            frameFresh = SettingsFreshness.isFresh(receivedAtMs: coffeeSession.settingsObservedAtMs, nowMs: now)
        case .sleepPart:
            frameFresh = SleepScheduleFreshness.hasLiveReadbackPair(
                first: coffeeSession.sleepFirst,
                firstAtMs: coffeeSession.sleepFirstAtMs,
                second: coffeeSession.sleepSecond,
                secondAtMs: coffeeSession.sleepSecondAtMs,
                nowMs: now
            )
        default:
            frameFresh = TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: now)
        }

        let hasFreshAwakeOrAsleepIdle: Bool = {
            guard let idle = coffeeSession.lastIdle,
                  TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: now) else {
                return false
            }
            return (idle.sleepStateRaw == 0 && CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits))
                || idle.sleepStateRaw == 1
        }()

        let effectiveBrewStateForAutoClear: BrewPreparation.State =
            (interPourPreheatInFlight || interPourCancelInFlight || activeSequence != nil)
            ? .writing
            : brewPreparation.state

        let target = MachineWriteAutoClearPolicy.evaluateAutoClear(
            MachineWriteAutoClearPolicy.AutoClearFacts(
                recoveryKind: machineWriteRecovery.kind,
                recoveryMatchesConnectedDevice: machineWriteRecovery.matchesDevice(coffeeSession.address),
                connectedReady: coffeeSession.state == .ready,
                connectedAddressPresent: coffeeSession.address != nil,
                downlinkControlUnresponsive: coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive,
                opaqueV2RecoveryFence: false,
                splitOwned: false,
                frame: liveFrame,
                frameFresh: frameFresh,
                brewState: effectiveBrewStateForAutoClear,
                brewWaitConsumedByActiveShot: brewWaitConsumedByActiveShot,
                settingsState: settingsTracker.state,
                cupResetState: cupResetTracker.state,
                scheduleState: sleepScheduleTracker.state,
                sleepNowState: sleepNowTracker.state,
                idleSerialAfterBoundary: bridgeIdleSerial > recoveryAfterBrewWaitIdleSerial,
                sleepSerialAfterBoundary: bridgeIdleSerial > recoveryAfterSleepSerial,
                settingsFreshAfterBoundary: hasFreshSettingsForAutoClear(nowMs: now),
                cupPairMatchedAfterBoundary: hasFreshCupPairForAutoClear(),
                schedulePairFreshAfterBoundary: hasFreshSchedulePairForAutoClear(nowMs: now),
                hasFreshAwakeOrAsleepIdle: hasFreshAwakeOrAsleepIdle
            )
        )
        if target != .none {
            _ = applyMachineWriteClearTarget(target, logTagSuffix: "auto_cleared")
        }
    }

    private func autoRecoverUnknownReadbacks(nowMs: Int64) {
        guard !isShutDown && !shutdownInFlight else { return }
        let recoveryKind = machineWriteRecovery.kind
        let readbackKey: RecoveryReadbackKey?
        if coffeeSession.state == .ready,
           let addr = coffeeSession.address?.uppercased(),
           let kind = recoveryKind,
           (kind == .setting || kind == .cupReset || kind == .sleepSchedule) {
            readbackKey = RecoveryReadbackKey(kind: kind, address: addr, generation: coffeeSession.generation)
        } else {
            readbackKey = nil
        }

        if readbackKey != recoveryReadbackKeySeen {
            recoveryReadbackKeySeen = readbackKey
            recoveryReadbackObservedAtMs = readbackKey != nil ? nowMs : 0
            lastRecoveryReadbackRefreshAtMs = nil
        }
        guard let key = readbackKey else { return }

        let awakeClearIdleFresh: Bool = {
            guard let idle = coffeeSession.lastIdle,
                  TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: nowMs) else {
                return false
            }
            return idle.sleepStateRaw == 0 && CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits)
        }()

        let alreadyFresh: Bool
        switch key.kind {
        case .setting:
            alreadyFresh = hasFreshSettingsForAutoClear(nowMs: nowMs)
        case .cupReset:
            alreadyFresh = hasFreshCupPairForAutoClear()
        case .sleepSchedule:
            alreadyFresh = hasFreshSchedulePairForAutoClear(nowMs: nowMs)
        default:
            alreadyFresh = true
        }

        let specificEligible: Bool
        switch key.kind {
        case .setting:
            specificEligible = settingsTracker.state == .unknown && coffeeSession.canRefreshUnknownBoilerSettings
        case .sleepSchedule:
            specificEligible = sleepScheduleTracker.state == .unknown && coffeeSession.canRefreshUnknownSleepSchedule
        default:
            specificEligible = false
        }

        let elapsedSinceObserved = max(nowMs - recoveryReadbackObservedAtMs, 0)
        let elapsedSinceLast = lastRecoveryReadbackRefreshAtMs.map { max(nowMs - $0, 0) }
        let otherWriteBusy = brewPreparation.active
            || MachineRecoveryActivity.isBusy(settingsTracker.state)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || interPourPreheatInFlight
            || interPourCancelInFlight

        let shouldRefresh = MachineWriteAutoClearPolicy.shouldRequestRecoveryReadback(
            MachineWriteAutoClearPolicy.RecoveryReadbackRefreshFacts(
                recoveryKind: key.kind,
                recoveryMatchesConnectedDevice: machineWriteRecovery.matchesDevice(coffeeSession.address),
                connectedReady: coffeeSession.state == .ready,
                downlinkControlUnresponsive: coffeeSession.downlinkUnresponsive || downlinkRecovery.snapshot.isControlUnresponsive,
                opaqueV2RecoveryFence: false,
                splitOwned: false,
                awakeClearIdleFresh: awakeClearIdleFresh,
                extractionActive: manualShotActive || isShotUnsettled(currentEffectiveShotState()) || activeSequence != nil,
                shotRecoveryPending: shotRecovery.pending || manualSafetyKey != nil,
                leverActive: false,
                otherWriteBusy: otherWriteBusy,
                refreshBusy: staleSettingRefreshInFlight || recoveryReadbackRefreshInFlight || autoRefreshInFlight || coffeeSession.boilerSettingsRecoveryBusy || coffeeSession.sleepScheduleRecoveryBusy,
                canRefreshStaleSettings: coffeeSession.canRefreshStaleSettings,
                specificRecoveryRefreshEligible: specificEligible,
                alreadyHasFreshEvidence: alreadyFresh,
                settingsState: settingsTracker.state,
                cupResetState: cupResetTracker.state,
                scheduleState: sleepScheduleTracker.state,
                elapsedSinceObservedMs: elapsedSinceObserved,
                elapsedSinceLastRefreshMs: elapsedSinceLast
            )
        )
        guard shouldRefresh else { return }

        let expectedGen = coffeeSession.generation
        let expectedKind = key.kind
        let startShutdownSeq = shutdownSequence
        lastRecoveryReadbackRefreshAtMs = nowMs
        recoveryReadbackRefreshInFlight = true
        noteSettingsReadbackGap(atMs: nowMs)
        traceStore?.record(kind: "recovery.readback_refresh_started", fields: [
            "kind": expectedKind.rawValue,
        ])
        coffeeSession.refreshStaleSettings(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                let nowCheck = self.clock()
                guard !self.isShutDown,
                      !self.shutdownInFlight,
                      self.shutdownSequence == startShutdownSeq,
                      self.coffeeSession.generation == expectedGen,
                      self.coffeeSession.state == .ready,
                      !self.coffeeSession.downlinkUnresponsive,
                      !self.downlinkRecovery.snapshot.isControlUnresponsive,
                      self.machineWriteRecovery.kind == expectedKind,
                      self.machineWriteRecovery.matchesDevice(self.coffeeSession.address),
                      !self.manualShotActive,
                      !self.isShotUnsettled(self.currentEffectiveShotState()),
                      self.activeSequence == nil,
                      !self.shotRecovery.pending,
                      self.manualSafetyKey == nil,
                      !self.brewPreparation.active,
                      !MachineRecoveryActivity.isBusy(self.settingsTracker.state),
                      !MachineRecoveryActivity.isBusy(self.cupResetTracker.state),
                      !MachineRecoveryActivity.isBusy(self.sleepScheduleTracker.state),
                      !MachineRecoveryActivity.isBusy(self.sleepNowTracker.state),
                      let idle = self.coffeeSession.lastIdle,
                      TelemetryFreshness.isFresh(atMs: self.coffeeSession.lastIdleAtMs, nowMs: nowCheck),
                      idle.sleepStateRaw == 0,
                      CoffeeAlarmPolicy.permitsNewControl(idle.alarmBits) else {
                    return false
                }
                return true
            },
            forceFreshReadback: true,
            requireSleepSchedule: expectedKind == .sleepSchedule,
            done: { [weak self] result in
                guard let self else { return }
                self.recoveryReadbackRefreshInFlight = false
                self.traceStore?.record(kind: "recovery.readback_refresh_finished", fields: [
                    "kind": expectedKind.rawValue,
                    "result": Self.gattResultLabel(result),
                ])
                self.notifyStateChanged()
            }
        )
    }

    // MARK: - Passive Physical-Lever Shot & Preheat Handoff (#370/#367/#379)

    private func handlePassiveShotEvents(_ events: [PassiveShotDetector.Event], receivedAtMs: Int64) {
        guard !events.isEmpty else { return }
        for event in events {
            switch event {
            case .started(_, let second, let kind):
                cancelPostStopDripObserver()
                passiveShotSerial &+= 1
                passiveCommitted = false
                passiveArmedRecovery = false
                passiveMayClearRecovery = false
                passiveRecoveryOwner = nil
                consumeActivePreheatForPassiveShot(currentAddress: coffeeSession.address)
                try? passiveScaleTare.begin(
                    id: "passive-\(passiveShotSerial)",
                    startedAtMs: receivedAtMs,
                    initialElapsedSeconds: second.frame.elapsedSeconds,
                    scaleReadyAtStart: scaleSession.state == .ready,
                    initialScaleEpoch: scaleSession.generation
                )
                lastObservedPassiveBaselineGen = 0
                latestLeverOpeningPercent = (kind == .manual) ? ManualLeverOpening.extractPercent(second.frame) : nil
                traceStore?.record(kind: "shot.passive_started", fields: [
                    "kind": kind.rawValue,
                    "slot": String(second.frame.slotOrPhase),
                ])
            case .point(let timed):
                if passiveShot.kind == .manual {
                    latestLeverOpeningPercent = ManualLeverOpening.extractPercent(timed.frame)
                } else {
                    latestLeverOpeningPercent = nil
                }
            case .committed:
                passiveCommitted = true
                if !shotRecovery.pending, let addr = coffeeSession.address {
                    if shotRecovery.arm(addr) {
                        passiveArmedRecovery = true
                        passiveMayClearRecovery = true
                        passiveRecoveryOwner = shotRecovery.captureOwnership()
                    } else {
                        manualSafetyKey = "service_event_shot_arm_failed"
                    }
                }
                traceStore?.record(kind: "shot.passive_committed", fields: [
                    "kind": passiveShot.kind?.rawValue ?? "unknown",
                ])
            case .ended:
                latestLeverOpeningPercent = nil
                passiveScaleTare.reset()
                lastObservedPassiveBaselineGen = 0
                if passiveCommitted || passiveArmedRecovery {
                    clearPassiveRecovery(requireDeviceMatch: true)
                }
                clearPassiveBrewWaitRecovery(requireDeviceMatch: true)
                passiveCommitted = false
                traceStore?.record(kind: "shot.passive_ended", fields: [:])
            case .interrupted:
                latestLeverOpeningPercent = nil
                passiveScaleTare.reset()
                lastObservedPassiveBaselineGen = 0
            }
        }
    }

    private func consumeActivePreheatForPassiveShot(currentAddress: String?) {
        guard brewPreparation.state == .waitingTemp || brewPreparation.state == .ready else { return }
        brewPreparation.consumed()
        if machineWriteRecovery.kind == .brewWait,
           machineWriteRecovery.matchesDevice(currentAddress) {
            passiveBrewWaitOwner = machineWriteRecovery.captureOwnership()
            brewWaitPassiveShotStarted = true
            traceStore?.record(kind: "brew_wait.consumed_by_passive_shot", fields: [
                "kind": passiveShot.kind?.rawValue ?? "unknown",
            ])
        }
    }

    private func clearPassiveBrewWaitRecovery(requireDeviceMatch: Bool) {
        guard brewWaitPassiveShotStarted else { return }
        let owner = passiveBrewWaitOwner
        brewWaitPassiveShotStarted = false
        passiveBrewWaitOwner = nil
        if machineWriteRecovery.kind == .brewWait,
           (!requireDeviceMatch || machineWriteRecovery.matchesDevice(coffeeSession.address)) {
            if !clearMachineWriteRecovery(owner: owner) {
                brewRecoveryClearFailed = true
                traceStore?.record(kind: "brew_wait.recovery_clear_failed", fields: [:])
            }
        }
    }

    private func clearPassiveRecovery(requireDeviceMatch: Bool) {
        let matched = !requireDeviceMatch || shotRecovery.matchesDevice(coffeeSession.address)
        let cleared: Bool
        if let owner = passiveRecoveryOwner {
            cleared = passiveMayClearRecovery && matched && shotRecovery.clear(owner: owner)
        } else {
            cleared = passiveMayClearRecovery && matched && shotRecovery.clear()
        }
        manualSafetyKey = PassiveRecoveryResolution.nextManualSafetyKey(
            currentKey: manualSafetyKey,
            cleared: cleared,
            shotRecoveryStillPending: shotRecovery.pending,
            clearFailedKey: "service_event_shot_clear_failed"
        )
        passiveArmedRecovery = false
        passiveMayClearRecovery = false
        passiveRecoveryOwner = nil
    }

    public func dismissReconnectedNotice() {
        downlinkRecovery.dismissReconnectedNotice()
    }

    /// Disconnects active sessions and detaches both drivers WITHOUT permanently closing `coordinator`,
    /// propagating transport-close errors instead of silently swallowing them.
    public func shutdown() async throws {
        guard !isShutDown && !shutdownInFlight else { return }
        shutdownSequence &+= 1
        shutdownInFlight = true
        stopInternalTicker()
        syncRefreshPermitBox.setAllowed(false)
        defer { shutdownInFlight = false }
        watchdogDeadlines.removeAll()
        pendingIdleFreshStart = nil
        cancelPostStopDripObserver()
        activeShotCurveIdForDrip = nil
        settingsReadbackGapAtMs = nil
        autoRefreshInFlight = false
        recoveryReadbackRefreshInFlight = false
        recoveryReadbackKeySeen = nil
        lastRecoveryReadbackRefreshAtMs = nil
        autoSettingsRefresh.reset()
        boilerTargetSteps.sessionChanged(nil)
        bufferedExtractionSamples.removeAll()
        startPermitBox.clearAll()
        if passiveShot.disconnected() == .interrupted {
            brewWaitPassiveShotStarted = false
            passiveBrewWaitOwner = nil
            passiveCommitted = false
            passiveArmedRecovery = false
            passiveMayClearRecovery = false
            passiveRecoveryOwner = nil
        }
        passiveScaleTare.reset()
        latestLeverOpeningPercent = nil
        brewWaitAppShotStarted = false
        activeSequence = nil
        sequenceStatusCache = nil
        resetSequenceScaleTracking()
        projectedSequenceFrame = nil
        pendingRawExtractionForSequence = nil
        activeHotSwitch = nil
        lastFinishedHotSwitch = nil
        projectedHotSwitchFrame = nil
        interPourPreheatInFlight = false
        interPourCancelInFlight = false
        pendingDeferredInterPourCancelAddress = nil
        pendingInterPourPreheatOutcome = nil
        if !machineWriteRecovery.pending {
            brewRecoveryClearFailed = false
        }
        coffeeSession.disconnect()
        scaleSession.disconnect()
        var firstError: Error?
        do {
            try await coordinator.detachCoffeeDriver(expectedDriver: coffeeDriverBridge.activeTransportDriver)
        } catch {
            firstError = error
        }
        do {
            try await coordinator.detachScaleDriver(expectedDriver: scaleDriverBridge.activeTransportDriver)
        } catch {
            if firstError == nil {
                firstError = error
            }
        }
        if let firstError {
            if let coordErr = firstError as? BluetoothCoordinatorError {
                throw coordErr
            }
            throw BluetoothCoordinatorError.transportCloseFailed(firstError.localizedDescription)
        }
        isShutDown = true
        for continuation in stateNotificationContinuations.values {
            continuation.finish()
        }
        stateNotificationContinuations.removeAll()
    }

    // MARK: - Downlink Recovery Execution

    private func executeDownlinkActions(_ actions: [CoffeeDownlinkAction]) async {
        for action in actions {
            switch action {
            case .startReadOnlyProbe:
                let probeGen = coffeeSession.generation
                coffeeSession.probeDownlinkReadOnly(
                    beforeDispatch: { [weak self] in
                        guard let self else { return false }
                        return self.coffeeSession.state == .ready && !self.isShotUnsettled(self.extractionController.state)
                    },
                    done: { [weak self] result in
                        guard let self else { return }
                        let outcome: CoffeeDownlinkProbeOutcome
                        switch result {
                        case .succeeded:
                            outcome = .repliedOk
                        case .cancelled(let reason):
                            outcome = reason == "machine active" ? .abortedActive : .cancelledOrOther
                        case .unknown:
                            outcome = .timedOut
                        case .failed, .rejectedBeforeDispatch:
                            outcome = .cancelledOrOther
                        }
                        self.lastDownlinkProbeResultForTesting = result
                        self.lastDownlinkProbeOutcomeForTesting = outcome
                        let followUp = self.downlinkRecovery.onProbeResult(generation: probeGen, outcome: outcome)
                        if !followUp.isEmpty {
                            Task { @HoyiSessionActor [weak self] in
                                await self?.executeDownlinkActions(followUp)
                            }
                        }
                    }
                )
            case .cancelReadOnlyProbe:
                coffeeSession.cancelDownlinkProbe()
            case .executeBoundedAutoReconnect, .executeManualReconnectNow:
                await executeBoundedCoffeeReconnect()
            case .beginStopCleanupThenManualReconnect:
                extractionController.manualStop()
            }
        }
    }

    private func executeBoundedCoffeeReconnect() async {
        guard !isShutDown && !shutdownInFlight,
              let address = lastCoffeeAddress,
              let auth = lastCoffeeAuth,
              !coffeeConnectInFlight,
              !isShotUnsettled(extractionController.state) else {
            downlinkRecovery.onAutoReconnectStartRejected()
            return
        }
        coffeeConnectInFlight = true
        expectedReconnectInFlight = true
        defer {
            coffeeConnectInFlight = false
            expectedReconnectInFlight = false
        }
        let startShutdownSeq = shutdownSequence
        let previousCoffeeAddress = coffeeSession.address
        let previousDriverGen = coffeeDriverBridge.activeTransportGeneration
        let expectedDriverGen = coffeeDriverBridge.highestIssuedGeneration &+ 1
        guard let activeDriver = coffeeDriverBridge.activeTransportDriver else {
            downlinkRecovery.onAutoReconnectStartRejected()
            return
        }
        do {
            try await coordinator.validateCanConnectCoffee(address: address)
            guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq,
                  !isShotUnsettled(extractionController.state),
                  DeviceConnectionGate.mayConnectCoffee(
                      state: extractionController.state,
                      originalAddress: currentExtractionCoffeeAddress(),
                      requestedAddress: address
                  ) else {
                downlinkRecovery.onAutoReconnectStartRejected()
                return
            }
            try await coordinator.attachCoffeeDriver(activeDriver, address: address, generation: expectedDriverGen)
            guard !isShutDown && !shutdownInFlight && shutdownSequence == startShutdownSeq else {
                try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
                downlinkRecovery.onAutoReconnectStartRejected()
                return
            }
            guard !isShotUnsettled(extractionController.state),
                  DeviceConnectionGate.mayConnectCoffee(
                      state: extractionController.state,
                      originalAddress: currentExtractionCoffeeAddress(),
                      requestedAddress: address
                  ) else {
                if coffeeSession.state != .disconnected && coffeeSession.state != .failed,
                   let previousCoffeeAddress,
                   let previousDriverGen {
                    await coordinator.restoreCoffeeDriver(
                        activeDriver,
                        address: previousCoffeeAddress,
                        generation: previousDriverGen
                    )
                } else {
                    try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
                }
                downlinkRecovery.onAutoReconnectStartRejected()
                return
            }
            do {
                try coffeeSession.connect(address: address, authentication: auth, preserveUplinkOnSyncTimeout: true)
            } catch {
                try? await coordinator.detachCoffeeDriver(expectedDriver: activeDriver)
                throw error
            }
            await coordinator.notifyDriverWaitingForScanIfNeeded()
        } catch {
            downlinkRecovery.onAutoReconnectStartRejected()
        }
    }

    // MARK: - Internal Session Callbacks

    private func handleCoffeeStateChanged(_ newState: DeviceState) {
        if newState == .ready {
            boilerTargetSteps.sessionChanged(coffeeSession.generation)
            lastObservedSettingsSerialForBoilerProof = coffeeSession.settingsSerial
            downlinkRecovery.onCoffeeConnectedReady(
                generation: coffeeSession.generation,
                freshSettingsHandshake: coffeeSession.lastSettings != nil,
                uplinkOnlyDegraded: coffeeSession.downlinkUnresponsive
            )
        } else if newState == .disconnected || newState == .failed {
            settingsReadbackGapAtMs = nil
            pendingIdleFreshStart = nil
            autoRefreshInFlight = false
            recoveryReadbackRefreshInFlight = false
            recoveryReadbackKeySeen = nil
            lastRecoveryReadbackRefreshAtMs = nil
            autoSettingsRefresh.reset()
            boilerTargetSteps.sessionChanged(nil)
            if passiveShot.disconnected() == .interrupted {
                brewWaitPassiveShotStarted = false
                passiveBrewWaitOwner = nil
                passiveCommitted = false
                passiveArmedRecovery = false
                passiveMayClearRecovery = false
                passiveRecoveryOwner = nil
                passiveScaleTare.reset()
            }
            latestLeverOpeningPercent = nil
            brewWaitAppShotStarted = false
            projectedHotSwitchFrame = nil
            startPermitBox.clearActiveAdvancedCurve()
            recoveryAfterSettingsSerial = max(recoveryAfterSettingsSerial, bridgeSettingsSerial)
            recoveryAfterIdleSerial = max(recoveryAfterIdleSerial, bridgeIdleSerial)
            recoveryAfterSleepSerial = max(recoveryAfterSleepSerial, bridgeIdleSerial)
            recoveryAfterFirstSleepSerial = max(recoveryAfterFirstSleepSerial, bridgeSleepFirstSerial)
            recoveryAfterSecondSleepSerial = max(recoveryAfterSecondSleepSerial, bridgeSleepSecondSerial)
            recoveryAfterBrewWaitIdleSerial = max(recoveryAfterBrewWaitIdleSerial, bridgeIdleSerial)
            MachineWriteDisconnection(
                settings: settingsTracker,
                cups: cupResetTracker,
                schedule: sleepScheduleTracker,
                sleep: sleepNowTracker,
                brew: brewPreparation
            ).apply(
                MachineWriteDisconnection.Samples(
                    settings: bridgeSettingsSerial,
                    cupSettings: bridgeSettingsSerial,
                    cupIdle: bridgeIdleSerial,
                    sleepFirst: bridgeSleepFirstSerial,
                    sleepSecond: bridgeSleepSecondSerial,
                    sleep: bridgeIdleSerial
                )
            )
            downlinkRecovery.onCoffeeDisconnectedOrFailed(
                generation: coffeeSession.generation,
                isExpectedReconnectTransition: expectedReconnectInFlight
            )
            let coord = coordinator
            Task { await coord.syncConnectFallbackScanState() }
        }
        notifyStateChanged()
    }

    private func handleScaleStateChanged(_ newState: DeviceState) {
        let previousState = lastKnownScaleState
        lastKnownScaleState = newState
        if previousState != newState,
           (newState == .disconnected || newState == .failed || newState == .ready) {
            scaleEpoch += 1
        }
        if newState == .disconnected || newState == .failed {
            lastObservedPassiveBaselineGen = 0
            cancelPostStopDripObserver()
            scaleControl.disconnected()
            if let hs = activeHotSwitch, hs.active, hs.profile.requiresScale {
                let now = clock()
                syncHotSwitchRunningAnchor(nowMs: now)
                if extractionController.state == .running {
                    if case .stop(let reason, _) = hs.evaluate(nowMs: now, scaleReady: false) {
                        extractionController.stopWithReason(reason)
                    }
                }
            }
            extractionController.scaleDisconnected()
            passiveScaleTare.onScaleDisconnected()
            if activeSequence != nil,
               sequenceScaleMode,
               !sequenceStopRequested,
               let phase = sequenceStatusCache?.phase,
               phase == .pouring || phase == .resting {
                sequenceStopRequested = true
                sequenceStopReason = StopReason.scaleUnavailable.rawValue
                if phase == .pouring {
                    extractionController.manualStop()
                }
            }
            let coord = coordinator
            Task { await coord.syncConnectFallbackScanState() }
        }
        notifyStateChanged()
    }

    private func handleCoffeeFrame(_ frame: HoyiMessage, receivedAtMs: Int64) {
        let appShotInProgress = isShotUnsettled(extractionController.state) || activeSequence != nil
        switch frame {
        case .idle(let idle):
            bridgeIdleSerial &+= 1
            lastCoffeeFrame = frame
            lastCoffeeAtMs = receivedAtMs
            projectedHotSwitchFrame = nil
            settingsReadbackGapAtMs = nil
            lastAlarmBits = idle.alarmBits
            lastAlarmAtMs = receivedAtMs
            extractionController.machineFrame(frame, receivedAtMs: receivedAtMs)
            let cupIdleEvents = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .idle(serial: bridgeIdleSerial, count: idle.cupCount),
                clearRecord: { self.clearMachineWriteRecovery() }
            )
            if cupIdleEvents.contains(.confirmed) || cupIdleEvents.contains(.reconciled) {
                coffeeSession.clearCupResetRefresh()
                activeCupResetRecoveryOwner = nil
                activeCupResetToken = nil
                traceStore?.record(kind: "coffee.cup_reset.readback", fields: [
                    "outcome": cupIdleEvents.contains(.confirmed) ? "confirmed" : "reconciled",
                ])
            } else if idle.cupCount == 0,
                      cupResetTracker.state == .waitingZero,
                      coffeeSession.canRefreshCupResetSettings,
                      let cupToken = activeCupResetToken,
                      let cupOwner = activeCupResetRecoveryOwner,
                      machineWriteRecovery.owns(cupOwner),
                      cupResetTracker.permitsSettingsRefresh(token: cupToken) {
                coffeeSession.refreshCupResetSettings(
                    beforeDispatch: { [weak self] in
                        guard let self else { return false }
                        return self.machineWriteRecovery.owns(cupOwner)
                            && self.cupResetTracker.permitsSettingsRefresh(token: cupToken)
                            && self.coffeeSession.state == .ready
                            && !self.shotRecovery.pending
                    },
                    done: { [weak self] refreshResult in
                        self?.traceStore?.record(kind: "coffee.cup_reset.refresh", fields: [
                            "result": Self.gattResultLabel(refreshResult),
                        ])
                    }
                )
            }
            _ = OrdinaryWriteReadback.sleep(
                tracker: sleepNowTracker,
                recovery: machineWriteRecovery,
                serial: bridgeIdleSerial,
                sleepState: idle.sleepStateRaw,
                clearRecord: { self.clearMachineWriteRecovery() },
                publish: { event in
                    if event == .confirmed || event == .reconciled {
                        self.activeSleepNowRecoveryOwner = nil
                    }
                }
            )
            if brewPreparation.state == .waitingTemp {
                let comp = coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0
                let corrected = BrewPreparation.correctedTemperature(
                    rawHundredthsC: idle.brewTemperatureHundredthsC,
                    compensationTenthsC: comp
                )
                if brewPreparation.observe(sampleSerial: bridgeIdleSerial, correctedHundredthsC: corrected) {
                    if machineWriteRecovery.kind == .brewWait {
                        if !clearMachineWriteRecovery() {
                            brewRecoveryClearFailed = true
                            setLastMessage("Failed to clear preheat recovery marker")
                        }
                    }
                    restoredMachineWriteOrphan = false
                }
            }
            let passiveIdleEvents = passiveShot.observe(frame, atMs: receivedAtMs, appShotInProgress: appShotInProgress)
            handlePassiveShotEvents(passiveIdleEvents, receivedAtMs: receivedAtMs)
            if !passiveShot.active {
                latestLeverOpeningPercent = nil
            }
            tryAutoClearMachineWriteRecovery(frame: frame, receivedAtMs: receivedAtMs)
            if pendingIdleFreshStart != nil,
               coffeeSession.state == .ready,
               TelemetryFreshness.isFresh(atMs: receivedAtMs, nowMs: clock()) {
                Task { @HoyiSessionActor [weak self] in
                    await self?.resumePendingIdleFreshStart()
                }
            }
        case .extraction(let ext):
            lastCoffeeFrame = frame
            lastCoffeeAtMs = receivedAtMs
            settingsReadbackGapAtMs = nil
            pendingIdleFreshStart = nil
            if activeSequence != nil {
                pendingRawExtractionForSequence = (ext, receivedAtMs)
            } else if let hs = activeHotSwitch {
                syncHotSwitchRunningAnchor(nowMs: receivedAtMs)
                let projected = hs.projectExtractionFrame(ext, nowMs: receivedAtMs)
                projectedHotSwitchFrame = .extraction(projected)
                appendBufferedExtractionSample(projected, receivedAtMs: receivedAtMs)
            } else {
                appendBufferedExtractionSample(ext, receivedAtMs: receivedAtMs)
            }
            extractionController.machineFrame(frame, receivedAtMs: receivedAtMs)
            if activeHotSwitch != nil {
                evaluateActiveHotSwitch(nowMs: receivedAtMs)
            }
            let actions = downlinkRecovery.onExtractionTelemetryObserved(
                generation: coffeeSession.generation,
                atMs: receivedAtMs
            )
            if !actions.isEmpty {
                var remaining: [CoffeeDownlinkAction] = []
                for action in actions {
                    if action == .cancelReadOnlyProbe {
                        coffeeSession.cancelDownlinkProbe(reason: "machine active")
                    } else {
                        remaining.append(action)
                    }
                }
                if !remaining.isEmpty {
                    Task { @HoyiSessionActor [weak self] in
                        await self?.executeDownlinkActions(remaining)
                    }
                }
            }
            let passiveExtEvents = passiveShot.observe(frame, atMs: receivedAtMs, appShotInProgress: appShotInProgress)
            handlePassiveShotEvents(passiveExtEvents, receivedAtMs: receivedAtMs)
            tryAutoClearMachineWriteRecovery(frame: frame, receivedAtMs: receivedAtMs)
        case .settings(let settings):
            bridgeSettingsSerial &+= 1
            let serialBeforeProof = lastObservedSettingsSerialForBoilerProof
            let serialAfterProof = coffeeSession.settingsSerial
            lastObservedSettingsSerialForBoilerProof = serialAfterProof
            let trackedSetting = settingsTracker.change
            let allowBoilerReconciliation = coffeeSession.qualifiesBoilerSyncedSettings(intent: trackedSetting)
            _ = OrdinaryWriteReadback.settings(
                tracker: settingsTracker,
                recovery: machineWriteRecovery,
                serial: bridgeSettingsSerial,
                frame: settings,
                clearRecord: { self.clearMachineWriteRecovery() },
                allowBoilerReconciliation: allowBoilerReconciliation,
                publish: { event in
                    let settingName = trackedSetting.map(Self.settingLabel) ?? "unknown"
                    switch event {
                    case .confirmed:
                        self.coffeeSession.clearBoilerSettingsReadback()
                        self.activeSettingRecoveryOwner = nil
                        self.traceStore?.record(kind: "coffee.setting.readback", fields: [
                            "setting": settingName,
                            "outcome": "confirmed",
                            "brewTempC": String(settings.brewTemperatureC),
                            "steamTempC": String(settings.steamTemperatureC),
                        ])
                    case .reconciled:
                        self.coffeeSession.clearBoilerSettingsReadback()
                        self.activeSettingRecoveryOwner = nil
                        self.traceStore?.record(kind: "coffee.setting.readback", fields: [
                            "setting": settingName,
                            "outcome": "reconciled",
                            "brewTempC": String(settings.brewTemperatureC),
                            "steamTempC": String(settings.steamTemperatureC),
                        ])
                    case .clearFailed:
                        self.traceStore?.record(kind: "coffee.setting.failed", fields: [
                            "setting": settingName,
                            "reason": "recovery_clear_failed",
                        ])
                        self.setLastMessage("Failed to clear setting recovery marker")
                    }
                }
            )
            if boilerTargetSteps.active {
                boilerTargetSteps.observe(change: trackedSetting, state: settingsTracker.state)
                if boilerTargetSteps.inFlight == nil && boilerTargetSteps.active {
                    Task { @HoyiSessionActor [weak self] in
                        _ = await self?.drainBoilerTargetStepsIfIdle()
                    }
                }
            } else if boilerTargetSteps.uncertain {
                _ = boilerTargetSteps.proveNewBaseline(
                    sessionKey: coffeeSession.generation,
                    serialBefore: serialBeforeProof,
                    serialAfter: serialAfterProof
                )
            }
            let cupSettingsEvents = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .settings(serial: bridgeSettingsSerial, count: settings.cupCount),
                clearRecord: { self.clearMachineWriteRecovery() }
            )
            if cupSettingsEvents.contains(.confirmed) || cupSettingsEvents.contains(.reconciled) {
                coffeeSession.clearCupResetRefresh()
                activeCupResetRecoveryOwner = nil
                activeCupResetToken = nil
                traceStore?.record(kind: "coffee.cup_reset.readback", fields: [
                    "outcome": cupSettingsEvents.contains(.confirmed) ? "confirmed" : "reconciled",
                ])
            } else if cupSettingsEvents.contains(.clearFailed) {
                traceStore?.record(kind: "coffee.cup_reset.failed", fields: ["reason": "recovery_clear_failed"])
                setLastMessage("Failed to clear cup reset recovery marker")
            }
            tryAutoClearMachineWriteRecovery(frame: frame, receivedAtMs: receivedAtMs)
        case .sleepPart(let part):
            if part.firstDaySundayIndex == 0 {
                bridgeSleepFirstSerial &+= 1
            } else if part.firstDaySundayIndex == 4 {
                bridgeSleepSecondSerial &+= 1
            }
            let fresh = SleepScheduleFreshness.isFresh(
                first: coffeeSession.sleepFirst,
                firstAtMs: coffeeSession.sleepFirstAtMs,
                second: coffeeSession.sleepSecond,
                secondAtMs: coffeeSession.sleepSecondAtMs,
                nowMs: receivedAtMs
            )
            _ = OrdinaryWriteReadback.schedule(
                tracker: sleepScheduleTracker,
                recovery: machineWriteRecovery,
                fresh: fresh,
                firstSerial: bridgeSleepFirstSerial,
                secondSerial: bridgeSleepSecondSerial,
                first: coffeeSession.sleepFirst,
                second: coffeeSession.sleepSecond,
                clearRecord: { self.clearMachineWriteRecovery() },
                publish: { event in
                    switch event {
                    case .confirmed:
                        self.activeSleepScheduleRecoveryOwner = nil
                        self.coffeeSession.clearSleepScheduleReadback()
                        self.traceStore?.record(kind: "coffee.schedule.readback", fields: ["outcome": "confirmed"])
                    case .reconciled:
                        self.activeSleepScheduleRecoveryOwner = nil
                        self.coffeeSession.clearSleepScheduleReadback()
                        self.traceStore?.record(kind: "coffee.schedule.readback", fields: ["outcome": "reconciled"])
                    case .clearFailed:
                        self.traceStore?.record(kind: "coffee.schedule.failed", fields: ["reason": "recovery_clear_failed"])
                        self.setLastMessage("Failed to clear sleep schedule recovery marker")
                    }
                }
            )
            tryAutoClearMachineWriteRecovery(frame: frame, receivedAtMs: receivedAtMs)
        }
        notifyStateChanged()
    }

    private func handleScaleObservation(_ obs: ScaleObservation) {
        scaleSampleSerial &+= 1
        lastScaleObservation = obs
        if activeSequence != nil && sequenceScaleMode &&
            ScaleObservation.isEligibleForTargetWeight(
                evidence: obs.evidence,
                capabilities: scaleSession.scaleCapabilities
            ) &&
            ScaleReadingPolicy.isValidWeight(obs.hundredthsGram) {
            sequenceLastValidScaleAtMs = obs.receivedAtMs
        }
        scaleControl.sample(
            sampleSerial: scaleSampleSerial,
            hundredthsGram: obs.hundredthsGram,
            capturedAtMs: obs.receivedAtMs
        )
        extractionController.weight(obs)
        if let hs = activeHotSwitch {
            syncHotSwitchRunningAnchor(nowMs: obs.receivedAtMs)
            if ScaleObservation.isEligibleForTargetWeight(
                evidence: obs.evidence,
                capabilities: scaleSession.scaleCapabilities
            ) && ScaleReadingPolicy.isValidWeight(obs.hundredthsGram) {
                hs.observeScaleHeartbeat(atMs: obs.receivedAtMs)
                if hs.runningStarted,
                   let beverageHg = extractionController.confirmedBeverageHundredthsGram(
                       for: obs,
                       nowMs: obs.receivedAtMs
                   ) {
                    hs.observeBeverageWeight(beverageHg, atMs: obs.receivedAtMs)
                }
            }
            evaluateActiveHotSwitch(nowMs: obs.receivedAtMs)
        }
        if postStopDripObserver.isObserving,
           ScaleObservation.isEligibleForTargetWeight(
               evidence: obs.evidence,
               capabilities: scaleSession.scaleCapabilities
           ),
           ScaleReadingPolicy.isValidWeight(obs.hundredthsGram) {
            let status = postStopDripObserver.observeWeight(
                rawHundredthsGram: obs.hundredthsGram,
                receivedAtMs: obs.receivedAtMs,
                scaleEpoch: scaleEpoch,
                scaleReady: scaleSession.state == .ready
            )
            publishPostStopDripIfTerminal(status)
        }
        if manualShotActive && passiveScaleTare.active {
            let reading = WeightReading(hundredthsGram: obs.hundredthsGram, receivedAtMs: obs.receivedAtMs)
            let caps = scaleControl.capabilities
            let action = passiveScaleTare.evaluate(
                nowMs: obs.receivedAtMs,
                scaleReady: scaleControl.ready,
                scaleCanTare: caps.tare,
                reading: reading,
                scaleEpoch: scaleSession.generation,
                sampleSerial: scaleSampleSerial,
                tareBusy: standaloneTare.unresolved,
                scaleCanSoftwareTare: !caps.tare && caps.weight
            )
            if action == .cupPlacementRetare {
                scaleEpoch += 1
            }
            if let confirmedGen = passiveScaleTare.confirmedBaseline?.generation {
                if lastObservedPassiveBaselineGen > 0 && confirmedGen != lastObservedPassiveBaselineGen && action != .cupPlacementRetare {
                    scaleEpoch += 1
                }
                lastObservedPassiveBaselineGen = confirmedGen
            }
            if action == .tare || action == .cupPlacementRetare {
                scaleControl.tareBestEffort(
                    beforeDispatch: { [weak self] in
                        guard let self else { return false }
                        return self.manualShotActive && self.scaleControl.ready
                    },
                    done: { [weak self] result in
                        guard let self else { return }
                        self.passiveScaleTare.onTareResult(succeeded: result.isSuccess, atMs: self.clock())
                    }
                )
            }
        }
        notifyStateChanged()
    }

    private func syncHotSwitchRunningAnchor(nowMs: Int64) {
        if let hs = activeHotSwitch, !hs.runningStarted, extractionController.state == .running {
            hs.onRunningStarted(nowMs: nowMs)
        }
    }

    private func evaluateActiveHotSwitch(nowMs: Int64) {
        guard let hs = activeHotSwitch else { return }
        syncHotSwitchRunningAnchor(nowMs: nowMs)
        guard extractionController.state == .running else { return }

        let scaleReady = scaleSession.state == .ready
            && scaleSession.scaleCapabilities.eligibleForTargetWeight
        let action = hs.evaluate(nowMs: nowMs, scaleReady: scaleReady)
        switch action {
        case .none:
            break
        case .hotSwitch(let nextStageIndex, let parameters, let trigger):
            traceStore?.record(kind: "coffee.hotswitch.dispatch", fields: [
                "curveId": hs.curveId,
                "nextStage": String(nextStageIndex + 1),
                "trigger": trigger.rawValue,
                "maxWaterMl": String(parameters.maximumWaterMl),
            ])
            let accepted = extractionController.hotSwitch(
                parameters,
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return self.activeHotSwitch === hs
                        && self.coffeeSession.state == .ready
                        && !self.manualShotActive
                        && !self.hasBlockingAlarmNow(nowMs: self.clock())
                },
                done: { [weak self] result in
                    guard let self else { return }
                    let atMs = self.clock()
                    hs.onHotSwitchResult(result, nowMs: atMs)
                    self.traceStore?.record(kind: "coffee.hotswitch.result", fields: [
                        "curveId": hs.curveId,
                        "nextStage": String(nextStageIndex + 1),
                        "result": Self.gattResultLabel(result),
                    ])
                    if case .unknown = result {
                        self.startPermitBox.clearActiveAdvancedCurve()
                    }
                    self.notifyStateChanged()
                }
            )
            if !accepted {
                hs.onHotSwitchResult(
                    .rejectedBeforeDispatch(reason: "extraction controller rejected hot-switch"),
                    nowMs: nowMs
                )
            }
            notifyStateChanged()
        case .stop(let reason, let trigger):
            traceStore?.record(kind: "coffee.hotswitch.stop", fields: [
                "curveId": hs.curveId,
                "stopReason": reason.rawValue,
                "trigger": trigger.rawValue,
            ])
            extractionController.stopWithReason(reason)
            notifyStateChanged()
        }
    }

    private func resetSequenceScaleTracking() {
        sequenceScaleMode = false
        sequenceScaleBaselineHundredths = nil
        sequenceLastValidScaleAtMs = nil
    }

    private func hasHealthySequenceScale(nowMs: Int64) -> Bool {
        guard scaleSession.state == .ready,
              let obs = lastScaleObservation,
              ScaleObservation.isEligibleForTargetWeight(
                  evidence: obs.evidence,
                  capabilities: scaleSession.scaleCapabilities
              ),
              ScaleReadingPolicy.isFresh(
                  hundredthsGram: obs.hundredthsGram,
                  atMs: sequenceLastValidScaleAtMs ?? obs.receivedAtMs,
                  nowMs: nowMs
              ) else {
            return false
        }
        return true
    }

    private func applyPendingInterPourPreheatOutcomeIfNeeded(for seq: SequenceExecutionController) async {
        guard let pending = pendingInterPourPreheatOutcome, pending.seq === seq else {
            return
        }
        pendingInterPourPreheatOutcome = nil
        await seq.markInterPourPreheatResult(
            runIndex: pending.runIndex,
            targetC: pending.targetC,
            succeeded: pending.succeeded,
            unknown: pending.unknown,
            nowMs: pending.atMs
        )
        interPourPreheatInFlight = false
    }

    private func hasBlockingAlarmNow(nowMs: Int64) -> Bool {
        guard let bits = lastAlarmBits,
              TelemetryFreshness.isFresh(atMs: lastAlarmAtMs, nowMs: nowMs) else {
            return false
        }
        return !CoffeeAlarmPolicy.permitsNewControl(bits)
    }

    private func canRetrySequenceInRest(nowMs: Int64) -> Bool {
        coffeeSession.state == .ready
            && !coffeeSession.downlinkUnresponsive
            && !downlinkRecovery.snapshot.isControlUnresponsive
            && isFreshAwakeIdle(nowMs: nowMs)
            && !hasBlockingAlarmNow(nowMs: nowMs)
            && !machineWriteRecovery.pending
    }

    private func processActiveSequenceTick(_ seq: SequenceExecutionController, nowMs: Int64) async {
        guard !sequenceTickInFlight, activeSequence === seq else { return }
        sequenceTickInFlight = true
        defer { sequenceTickInFlight = false }

        // Drain any completed inter-pour 0x11 callback synchronously before evaluating rest/dispatch.
        await applyPendingInterPourPreheatOutcomeIfNeeded(for: seq)

        if let (ext, atMs) = pendingRawExtractionForSequence {
            pendingRawExtractionForSequence = nil
            let projected = await seq.projectExtractionFrame(ext, nowMs: atMs)
            projectedSequenceFrame = .extraction(projected)
            let comp = coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0
            let corrected = BrewPreparation.correctedTemperature(
                rawHundredthsC: ext.brewTemperatureHundredthsC,
                compensationTenthsC: comp
            )
            await seq.observeTelemetry(
                correctedHundredthsC: corrected,
                flowMlPerSec: Double(ext.flowTenthsMlPerSecond) / 10.0,
                isBrewing: ext.valveOpen && !ext.brewWait,
                boilerSetpointC: coffeeSession.lastSettings?.brewTemperatureC,
                nowMs: atMs
            )
        }

        if sequenceStopRequested {
            let needsStop = await seq.requestStop(reason: sequenceStopReason)
            sequenceStopRequested = false
            if needsStop {
                extractionController.manualStop()
            }
        }

        // Blocking hardware alarm immediately halts all remaining pours with zero retry
        // (without overwriting an already-requested stop reason while `.stopping`).
        if hasBlockingAlarmNow(nowMs: nowMs) {
            let phaseBeforeAlarm = await seq.phase
            if phaseBeforeAlarm == .pouring || phaseBeforeAlarm == .resting {
                let needsStop = await seq.requestStop(reason: "alarm")
                if needsStop {
                    extractionController.manualStop()
                }
            }
        }

        // Enforce scale-health stop and net-weight-above-baseline TARGET_WEIGHT stop for scale-mode sequences
        // only while active (never overwrite an already-requested stop reason while `.stopping`).
        if sequenceScaleMode {
            let phaseBeforeScaleCheck = await seq.phase
            if phaseBeforeScaleCheck == .pouring || phaseBeforeScaleCheck == .resting {
                if !hasHealthySequenceScale(nowMs: nowMs) {
                    let needsStop = await seq.requestStop(reason: StopReason.scaleUnavailable.rawValue)
                    if needsStop {
                        extractionController.manualStop()
                    }
                } else if let obs = lastScaleObservation, let baseline = sequenceScaleBaselineHundredths {
                    let netWeightHundredths = max(0, obs.hundredthsGram - baseline)
                    if await seq.checkTotalWeightReached(currentBeverageOrWeightHundredths: netWeightHundredths) {
                        let needsStop = await seq.requestStop(reason: StopReason.targetWeight.rawValue)
                        if needsStop {
                            extractionController.manualStop()
                        }
                    }
                }
            }
        }

        let underlying = extractionController.state
        await seq.onUnderlyingState(
            underlying,
            nowMs: nowMs,
            startRejectedBeforeTransport: extractionController.lastStartRejectedBeforeTransport,
            canRetryInRest: canRetrySequenceInRest(nowMs: nowMs)
        )

        var phase = await seq.phase
        if phase == .resting {
            let settings = coffeeSession.lastSettings
            let comp = settings?.brewCompensationTenthsC ?? 0
            let corrected: Int? = {
                guard let idle = coffeeSession.lastIdle,
                      TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: nowMs) else {
                    return nil
                }
                return BrewPreparation.correctedTemperature(
                    rawHundredthsC: idle.brewTemperatureHundredthsC,
                    compensationTenthsC: comp
                )
            }()
            if let idle = coffeeSession.lastIdle,
               let projectedRest = await seq.projectRestFrame(idle, nowMs: nowMs) {
                projectedSequenceFrame = .extraction(projectedRest)
            }
            if let corrected {
                await seq.observeRestTemperature(
                    correctedHundredthsC: corrected,
                    nowMs: nowMs,
                    boilerSetpointC: settings?.brewTemperatureC
                )
            }

            if coffeeSession.state == .ready,
               let settings,
               settings.studioMode,
               !machineWriteRecovery.pending,
               !interPourPreheatInFlight,
               let desiredPreheat = await seq.pendingInterPourPreheatTarget(
                   studioMode: true,
                   boilerSetpointC: settings.brewTemperatureC,
                   correctedHundredthsC: corrected,
                   boilerHeatingEnabled: settings.brewHeating,
                   firmwareInteger: settings.firmwareInteger,
                   nowMs: nowMs
               ) {
                let nextIndex = (await seq.currentRunIndex) + 1
                await dispatchSequenceInterPourPreheat(
                    seq: seq,
                    runIndex: nextIndex,
                    targetC: desiredPreheat,
                    nowMs: nowMs
                )
            }

            let action = await seq.evaluateRestTick(
                nowMs: nowMs,
                coffeeReady: coffeeSession.state == .ready,
                studioMode: settings?.studioMode ?? false,
                correctedHundredthsC: corrected,
                boilerHeatingEnabled: settings?.brewHeating,
                firmwareInteger: settings?.firmwareInteger
            )
            switch action {
            case .keepWaiting:
                break
            case .abortFailed(let reason):
                sequenceTerminalReason = reason
                setLastMessage(reason)
            case .dispatchNextRun(let run, let effectiveParameters, let allowThermalLeadStart):
                if sequenceScaleMode && !hasHealthySequenceScale(nowMs: nowMs) {
                    _ = await seq.requestStop(reason: StopReason.scaleUnavailable.rawValue)
                    break
                }
                guard !isShutDown && !shutdownInFlight,
                      coffeeSession.state == .ready,
                      !machineWriteRecovery.pending,
                      !interPourPreheatInFlight,
                      !hasBlockingAlarmNow(nowMs: nowMs),
                      coffeeSession.yieldSettingsReadbackForStart() else {
                    break
                }
                let owner = activeSequenceRecoveryOwner
                let started = extractionController.start(
                    parameters: effectiveParameters,
                    targetHundredthsGram: 0,
                    compensationHundredthsGram: 0,
                    suppressAutomaticTare: true,
                    allowThermalLeadStart: allowThermalLeadStart,
                    beforeDispatch: { [weak self] in
                        guard let self else { return false }
                        return self.activeSequence === seq
                            && !self.sequenceStopRequested
                            && (owner == nil || self.shotRecovery.owns(owner))
                            && self.coffeeSession.state == .ready
                            && !self.machineWriteRecovery.pending
                            && !self.hasBlockingAlarmNow(nowMs: self.clock())
                    }
                )
                if extractionController.state == .outcomeUnknown {
                    await seq.markDispatchFailed(
                        reason: SequenceExecutionController.reasonNextRunUnknown,
                        unknown: true
                    )
                } else if !started || extractionController.state == .idle {
                    let definitePreTransportReject = (extractionController.state == .idle || extractionController.state == .endedObserved)
                        && (!started || extractionController.lastStartRejectedBeforeTransport)
                    let retryAllowed = definitePreTransportReject && canRetrySequenceInRest(nowMs: nowMs)
                    _ = await seq.onSyncDispatchRejected(nowMs: nowMs, canRetryInRest: retryAllowed)
                } else {
                    _ = await seq.markNextRunDispatched(runIndex: run.index, nowMs: nowMs)
                }
            }
            phase = await seq.phase
        }

        switch phase {
        case .pouring, .resting, .stopping:
            sequenceStatusCache = await seq.liveStatus(nowMs: nowMs)
        case .abortedIdle, .endedObserved:
            while pendingInterPourPreheatOutcome != nil {
                await applyPendingInterPourPreheatOutcomeIfNeeded(for: seq)
            }
            let terminal = await seq.terminalReason
            let shouldCancelPreheat = await seq.consumeInterPourPreheatForCancel()
            if let hook = testBeforeSequenceTerminalCommit {
                await hook()
            }
            // Synchronous terminal commit (zero `await` below): drain any 0x11 callback that landed
            // during the `await seq.*` windows above so `interPourPreheatInFlight` never sticks `true`
            // and `0x11(0)` cancel is emitted immediately when the machine applied temporary preheat.
            let reentrantOutcome: (succeeded: Bool, unknown: Bool)?
            if let pending = pendingInterPourPreheatOutcome, pending.seq === seq {
                pendingInterPourPreheatOutcome = nil
                interPourPreheatInFlight = false
                reentrantOutcome = (pending.succeeded, pending.unknown)
            } else {
                reentrantOutcome = nil
            }
            let finishedAddress = coffeeSession.address
            sequenceTerminalReason = terminal
            sequenceStatusCache = nil
            resetSequenceScaleTracking()
            projectedSequenceFrame = nil
            pendingRawExtractionForSequence = nil
            activeSequence = nil
            activeSequenceRecoveryOwner = nil
            startPermitBox.clearActiveSequence()
            if !isShotUnsettled(extractionController.state) {
                if let owner = activeShotRecoveryOwner {
                    _ = shotRecovery.clear(owner: owner, matching: finishedAddress)
                } else {
                    _ = shotRecovery.clear()
                }
                activeShotRecoveryOwner = nil
                activeShotOwnedByController = false
                activeShotAddress = nil
                restoredShotRecoveryOrphan = false
                lastObservedStartSentAtMs = nil
            }
            if let reentrantOutcome {
                pendingDeferredInterPourCancelAddress = nil
                if reentrantOutcome.succeeded, !reentrantOutcome.unknown, let finishedAddress {
                    cancelSequenceInterPourPreheatIfNeeded(address: finishedAddress)
                }
            } else if shouldCancelPreheat, let finishedAddress {
                if interPourPreheatInFlight {
                    // Defer 0x11(0) cancel until the real in-flight 0x11 write callback settles.
                    pendingDeferredInterPourCancelAddress = finishedAddress
                } else {
                    pendingDeferredInterPourCancelAddress = nil
                    cancelSequenceInterPourPreheatIfNeeded(address: finishedAddress)
                }
            } else if !interPourPreheatInFlight {
                pendingDeferredInterPourCancelAddress = nil
            }
        case .outcomeUnknown:
            // Preserve shotRecovery marker strictly until manual confirmation after reconnecting & fresh idle.
            let terminal = await seq.terminalReason
            if let pending = pendingInterPourPreheatOutcome, pending.seq === seq {
                pendingInterPourPreheatOutcome = nil
                interPourPreheatInFlight = false
            }
            sequenceTerminalReason = terminal
            sequenceEndedAsUnknown = true
            sequenceStatusCache = nil
            resetSequenceScaleTracking()
            projectedSequenceFrame = nil
            pendingRawExtractionForSequence = nil
            pendingDeferredInterPourCancelAddress = nil
            activeSequence = nil
            activeSequenceRecoveryOwner = nil
            startPermitBox.clearActiveSequence()
            if let reason = sequenceTerminalReason {
                setLastMessage(reason)
            }
        }
    }

    private func cancelSequenceInterPourPreheatIfNeeded(address: String) {
        guard coffeeSession.state == .ready,
              !machineWriteRecovery.pending,
              !shotRecovery.pending,
              !interPourCancelInFlight else {
            return
        }
        guard machineWriteRecovery.arm(kind: .brewWait, address: address) else {
            brewRecoveryClearFailed = true
            setLastMessage("Failed to persist inter-pour preheat cancel marker")
            return
        }
        recoveryAfterBrewWaitIdleSerial = bridgeIdleSerial
        let owner = machineWriteRecovery.captureOwnership()
        interPourCancelInFlight = true
        coffeeSession.setBrewWait(
            celsius: 0,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.coffeeSession.state == .ready
                    && self.activeSequence == nil
                    && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                self.interPourCancelInFlight = false
                if result.isSuccess {
                    if !self.clearMachineWriteRecovery(owner: owner, matching: address) {
                        self.brewRecoveryClearFailed = true
                        self.setLastMessage("Failed to clear inter-pour preheat cancel marker")
                    }
                } else if Self.didDefinitelyNotExecute(result) {
                    if !self.clearMachineWriteRecovery(owner: owner, matching: address) {
                        self.brewRecoveryClearFailed = true
                        self.setLastMessage("Failed to clear inter-pour preheat cancel marker")
                    }
                    self.setLastMessage(Self.failureDescription(result))
                } else {
                    // UNKNOWN cancel outcome keeps durable marker armed until manual acknowledgement.
                    self.setLastMessage(SequenceExecutionController.reasonInterPourPreheatUnknown)
                }
            }
        )
    }

    private func dispatchSequenceInterPourPreheat(
        seq: SequenceExecutionController,
        runIndex: Int,
        targetC: Int,
        nowMs: Int64
    ) async {
        guard let address = coffeeSession.address,
              await seq.markInterPourPreheatRequesting(runIndex: runIndex, targetC: targetC, nowMs: nowMs) else {
            return
        }
        guard machineWriteRecovery.arm(kind: .brewWait, address: address) else {
            await seq.markInterPourPreheatResult(runIndex: runIndex, targetC: targetC, succeeded: false, unknown: false, nowMs: nowMs)
            return
        }
        recoveryAfterBrewWaitIdleSerial = bridgeIdleSerial
        let owner = machineWriteRecovery.captureOwnership()
        interPourPreheatInFlight = true
        coffeeSession.setBrewWait(
            celsius: targetC,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.activeSequence === seq
                    && self.coffeeSession.state == .ready
                    && self.machineWriteRecovery.owns(owner)
                    && !self.sequenceStopRequested
            },
            callback: { [weak self] result in
                guard let self else { return }
                let sequenceStillActive = (self.activeSequence === seq)
                let deferredCancelAddress = self.pendingDeferredInterPourCancelAddress
                if !sequenceStillActive {
                    self.interPourPreheatInFlight = false
                    self.pendingDeferredInterPourCancelAddress = nil
                }
                if result.isSuccess {
                    if !self.clearMachineWriteRecovery(owner: owner, matching: address) {
                        self.brewRecoveryClearFailed = true
                        self.setLastMessage("Failed to clear inter-pour preheat recovery marker")
                    }
                    if sequenceStillActive {
                        self.pendingInterPourPreheatOutcome = (
                            seq: seq,
                            runIndex: runIndex,
                            targetC: targetC,
                            succeeded: true,
                            unknown: false,
                            atMs: self.clock()
                        )
                    } else if let deferredCancelAddress {
                        self.cancelSequenceInterPourPreheatIfNeeded(address: deferredCancelAddress)
                    }
                } else if Self.didDefinitelyNotExecute(result) {
                    if !self.clearMachineWriteRecovery(owner: owner, matching: address) {
                        self.brewRecoveryClearFailed = true
                        self.setLastMessage("Failed to clear inter-pour preheat recovery marker")
                    }
                    if sequenceStillActive {
                        self.pendingInterPourPreheatOutcome = (
                            seq: seq,
                            runIndex: runIndex,
                            targetC: targetC,
                            succeeded: false,
                            unknown: false,
                            atMs: self.clock()
                        )
                    }
                } else {
                    // UNKNOWN inter-pour 0x11 outcome: keep durable marker armed and halt sequence immediately.
                    self.setLastMessage(SequenceExecutionController.reasonInterPourPreheatUnknown)
                    if sequenceStillActive {
                        self.pendingInterPourPreheatOutcome = (
                            seq: seq,
                            runIndex: runIndex,
                            targetC: targetC,
                            succeeded: false,
                            unknown: true,
                            atMs: self.clock()
                        )
                    }
                }
            }
        )
    }

    private func isShotUnsettled(_ state: ExtractionState) -> Bool {
        state == .starting || state == .running || state == .stopRequested || extractionController.preparingScale
    }

    private func isFreshAwakeIdle(nowMs: Int64) -> Bool {
        guard let idle = coffeeSession.lastIdle,
              TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: nowMs),
              idle.sleepStateRaw == 0 else {
            return false
        }
        return true
    }

    private static func didDefinitelyNotExecute(_ result: GattOperationResult) -> Bool {
        switch result {
        case .failed, .rejectedBeforeDispatch, .cancelled:
            return true
        case .succeeded, .unknown:
            return false
        }
    }

    private static func failureDescription(_ result: GattOperationResult) -> String {
        switch result {
        case .failed(let reason), .rejectedBeforeDispatch(let reason), .cancelled(let reason), .unknown(let reason):
            return reason
        case .succeeded:
            return ""
        }
    }

    private static func gattResultLabel(_ result: GattOperationResult) -> String {
        switch result {
        case .succeeded: return "succeeded"
        case .failed(let reason): return "failed:\(reason)"
        case .rejectedBeforeDispatch(let reason): return "rejected:\(reason)"
        case .cancelled(let reason): return "cancelled:\(reason)"
        case .unknown(let reason): return "unknown:\(reason)"
        }
    }

    private static func settingLabel(_ change: MachineSettingChange) -> String {
        switch change {
        case .brewTemperature(let c): return "brew_temp_\(c)C"
        case .brewCompensation(let c): return "brew_comp_\(c)C"
        case .steamTemperature(let c): return "steam_temp_\(c)C"
        case .standbyDelay(let minutes, _): return "standby_delay_\(minutes)m"
        case .standbyTemperature(let c, _): return "standby_temp_\(c)C"
        case .brewHeating(let on): return "brew_heating_\(on)"
        case .steamHeating(let on): return "steam_heating_\(on)"
        case .light(let on): return "light_\(on)"
        case .runMode(let studio): return "run_mode_studio_\(studio)"
        case .waterSupply(let piped): return "water_piped_\(piped)"
        case .leverMode(let pressure, let flow): return "lever_p\(pressure)_f\(flow)"
        case .sleepScheduleEnabled(let on): return "sleep_schedule_\(on)"
        }
    }
}
