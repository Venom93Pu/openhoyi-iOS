import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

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
    public let lastStopReason: StopReason?
    public let lastMessage: String?
    public let lastMessageSeq: UInt64

    public init(
        nowMs: Int64,
        coffeeState: DeviceState,
        coffeeAddress: String?,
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
        lastStopReason: StopReason?,
        lastMessage: String?,
        lastMessageSeq: UInt64 = 0
    ) {
        self.nowMs = nowMs
        self.coffeeState = coffeeState
        self.coffeeAddress = coffeeAddress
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
        self.lastStopReason = lastStopReason
        self.lastMessage = lastMessage
        self.lastMessageSeq = lastMessageSeq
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
    private var watchdogDeadlines: [WatchdogDeadline] = []
    private var writeWatchdog: MachineWriteWatchdog!

    // Active-vs-orphan recovery ownership tracking
    private var restoredShotRecoveryOrphan: Bool
    private var restoredMachineWriteOrphan: Bool
    private var brewRecoveryClearFailed: Bool = false
    private var activeShotOwnedByController: Bool = false
    private var activeShotRecoveryOwner: RecoveryOwnership?
    private var activeShotAddress: String?
    private var lastObservedStartSentAtMs: Int64?

    // Per-role connection serialization & shutdown lifecycle guards (prevent cross-`await` races)
    private var coffeeConnectInFlight: Bool = false
    private var scaleConnectInFlight: Bool = false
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
    private var lastShotState: ExtractionState = .idle
    private var lastMessage: String?
    private var lastMessageSeq: UInt64 = 0

    // Test-only inspection & deterministic suspension seams (no-op in production).
    var testAfterValidateCanReplaceScale: (@HoyiSessionActor () async -> Void)?
    var testAfterAttachCoffeeDriver: (@HoyiSessionActor () async -> Void)?
    private(set) var lastDownlinkProbeResultForTesting: GattOperationResult?
    private(set) var lastDownlinkProbeOutcomeForTesting: CoffeeDownlinkProbeOutcome?

    var downlinkSnapshotForTesting: CoffeeDownlinkSnapshot { downlinkRecovery.snapshot }
    var coffeeDownlinkProbeBusyForTesting: Bool { coffeeSession.downlinkProbeBusy }
    var settingsTrackerStateForTesting: SettingsWriteTracker.State { settingsTracker.state }
    var hasPendingWatchdogDeadlineForTesting: Bool { !watchdogDeadlines.isEmpty }

    func setTestAfterValidateCanReplaceScale(_ hook: (@HoyiSessionActor () async -> Void)?) {
        testAfterValidateCanReplaceScale = hook
    }

    func setTestAfterAttachCoffeeDriver(_ hook: (@HoyiSessionActor () async -> Void)?) {
        testAfterAttachCoffeeDriver = hook
    }

    public init(
        recoveryDirectory: URL,
        traceStore: TraceStore?,
        allowedStartFrames: Set<String>,
        backend: any BLECentralBackend = CoreBluetoothCentralBackend(),
        coordinator: CentralManagerCoordinator? = nil,
        clock: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        coffeeDriverFactory: CoffeeDriverFactory? = nil,
        scaleDriverFactory: ScaleDriverFactory? = nil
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
                    settings: self.coffeeSession.settingsSerial,
                    cupSettings: self.coffeeSession.settingsSerial,
                    cupIdle: self.coffeeSession.idleSerial,
                    sleepFirst: self.coffeeSession.sleepFirstSerial,
                    sleepSecond: self.coffeeSession.sleepSecondSerial,
                    sleep: self.coffeeSession.idleSerial
                )
            }
        )

        try rebuildCoffeePipeline()
        try rebuildScalePipeline(adapter: BookooScaleProtocolAdapter, protocolId: nil)
    }

    // MARK: - Pipeline Builders

    private func rebuildCoffeePipeline() throws {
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
        _ = scaleDriverBridge.rebind(to: session) { events in
            scaleFactory(adapter, events)
        }
    }

    // MARK: - Periodic Tick & Snapshot Projection

    public func tick() async -> LiveRuntimeSnapshot {
        let now = clock()
        drainWatchdogDeadlines(nowMs: now)

        coffeeSession.tick()
        scaleSession.tick()
        scaleControl.tick()
        extractionController.tick()

        // Forward 0x02 handoff timestamp once per shot to CoffeeDownlinkRecovery.
        if let sentAt = extractionController.machineStartSentAtMs, sentAt != lastObservedStartSentAtMs {
            lastObservedStartSentAtMs = sentAt
            downlinkRecovery.onStartCommandSent(generation: coffeeSession.generation, sentAtMs: sentAt)
        }

        let currentShotState = extractionController.state
        let shotUnsettled = isShotUnsettled(currentShotState)
        if activeShotOwnedByController && !shotUnsettled {
            if currentShotState == .endedObserved || currentShotState == .idle {
                if let owner = activeShotRecoveryOwner {
                    _ = shotRecovery.clear(owner: owner, matching: coffeeSession.address)
                } else {
                    _ = shotRecovery.clear()
                }
                activeShotRecoveryOwner = nil
                activeShotOwnedByController = false
                activeShotAddress = nil
                restoredShotRecoveryOrphan = false
                lastObservedStartSentAtMs = nil
            }
        }

        let isAwakeIdle = isFreshAwakeIdle(nowMs: now)
        let actions = downlinkRecovery.tick(
            nowMs: now,
            coffeeState: coffeeSession.state,
            generation: coffeeSession.generation,
            shotState: currentShotState,
            isMachineAwakeIdle: isAwakeIdle,
            isManualLeverActive: false,
            canProbeNow: coffeeSession.canProbeDownlink
        )
        await executeDownlinkActions(actions)

        if currentShotState != lastShotState {
            let wasUnsettled = isShotUnsettled(lastShotState)
            lastShotState = currentShotState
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
                    isManualLeverActive: false,
                    canProbeNow: coffeeSession.canProbeDownlink
                )
                await executeDownlinkActions(settledActions)
            }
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

        let shotUnsettled = isShotUnsettled(extractionController.state)
        let genuineShotUnknown = extractionController.state == .outcomeUnknown
            || (restoredShotRecoveryOrphan && shotRecovery.pending)
            || (shotRecovery.pending && !shotUnsettled && !activeShotOwnedByController)

        let preheatUnknown = brewPreparation.state == .unknown
            || (brewRecoveryClearFailed && machineWriteRecovery.pending && machineWriteRecovery.kind == .brewWait)
            || (restoredMachineWriteOrphan && machineWriteRecovery.kind == .brewWait && !MachineRecoveryActivity.isBusy(brewPreparation.state))

        let resolvedUnknownWriteKind = computeGenuineUnknownWriteKind()

        return LiveRuntimeSnapshot(
            nowMs: nowMs,
            coffeeState: coffeeSession.state,
            coffeeAddress: coffeeSession.address,
            scaleState: scaleSession.state,
            scaleAddress: scaleSession.address,
            scaleProtocolId: activeScaleProtocolId,
            scaleCapabilities: scaleSession.state == .ready ? scaleSession.scaleCapabilities : nil,
            scaleObservation: lastScaleObservation,
            coffeeFrame: lastCoffeeFrame,
            coffeeAtMs: lastCoffeeAtMs,
            alarmBits: lastAlarmBits,
            alarmAtMs: lastAlarmAtMs,
            settings: coffeeSession.lastSettings,
            settingsAtMs: coffeeSession.settingsObservedAtMs,
            sleepSchedule: schedule,
            sleepRaw: sleepRaw,
            correctedTempHundredthsC: corrected,
            shotState: extractionController.state,
            brewPreparationState: brewPreparation.state,
            preheatTargetC: brewPreparation.targetC,
            downlinkUnresponsive: coffeeSession.downlinkUnresponsive || dl.isControlUnresponsive,
            startUnresponsive: dl.isStartUnresponsive,
            reconnectedNotice: dl.showReconnectedNotice,
            unknownWriteKind: resolvedUnknownWriteKind,
            shotRecoveryUnknown: genuineShotUnknown,
            preheatRecoveryUnknown: preheatUnknown,
            tareStatus: standaloneTare.state,
            lastStopReason: extractionController.stopReason,
            lastMessage: lastMessage,
            lastMessageSeq: lastMessageSeq
        )
    }

    private func setLastMessage(_ text: String?) {
        if let text, !text.isEmpty {
            lastMessage = text
            lastMessageSeq &+= 1
        } else {
            lastMessage = nil
        }
    }

    public func clearLastMessage(upToSeq: UInt64? = nil) {
        if let upToSeq, lastMessageSeq > upToSeq {
            return
        }
        lastMessage = nil
    }

    private func isAnyMachineWriteBusy() -> Bool {
        MachineRecoveryActivity.isBusy(settingsTracker.state)
            || MachineRecoveryActivity.isBusy(cupResetTracker.state)
            || MachineRecoveryActivity.isBusy(sleepNowTracker.state)
            || MachineRecoveryActivity.isBusy(sleepScheduleTracker.state)
            || MachineRecoveryActivity.isBusy(brewPreparation.state)
    }

    private func computeGenuineUnknownWriteKind() -> MachineWriteRecoveryState.Kind? {
        if settingsTracker.state == .unknown { return .setting }
        if cupResetTracker.state == .unknown { return .cupReset }
        if sleepNowTracker.state == .unknown { return .sleepNow }
        if sleepScheduleTracker.state == .unknown { return .sleepSchedule }
        if brewPreparation.state == .unknown { return .brewWait }
        // Cover .reconciled mismatched readbacks, disk-restored orphans, and failed durable clear() calls
        // on .confirmed or brew .ready without surfacing normal in-flight writes as UNKNOWN.
        if machineWriteRecovery.pending
            && (!isAnyMachineWriteBusy() || (brewRecoveryClearFailed && machineWriteRecovery.kind == .brewWait)) {
            return machineWriteRecovery.kind ?? .unknown
        }
        return nil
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

    // MARK: - Guarded Control Operations

    public func startExtraction(profile: CurveProfile) async -> String? {
        if restoredShotRecoveryOrphan || shotRecovery.pending || machineWriteRecovery.pending || computeGenuineUnknownWriteKind() != nil {
            return "Unresolved recovery state requires inspection before starting"
        }
        let now = clock()
        let block = ExtractionStartGate.block(
            targetHundredthsGram: profile.targetHundredthsGram,
            validated: allowedStartFrames.contains((try? CoffeeCommands.start(profile.parameters).frame.hex) ?? ""),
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
            return block.rawValue
        }
        guard let address = coffeeSession.address, shotRecovery.arm(address) else {
            return "Unable to persist shot recovery marker"
        }
        let owner = shotRecovery.captureOwnership()
        activeShotRecoveryOwner = owner
        activeShotOwnedByController = true
        activeShotAddress = address

        let started = extractionController.start(
            parameters: profile.parameters,
            targetHundredthsGram: profile.targetHundredthsGram,
            compensationHundredthsGram: profile.compensationHundredthsGram,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.shotRecovery.owns(owner)
                    && self.coffeeSession.state == .ready
                    && !self.machineWriteRecovery.pending
            }
        )
        if !started {
            if let owner {
                _ = shotRecovery.clear(owner: owner, matching: address)
            }
            activeShotRecoveryOwner = nil
            activeShotOwnedByController = false
            activeShotAddress = nil
            return "Extraction start rejected by safety gate"
        }
        lastShotState = extractionController.state
        await coordinator.updateExtractionState(lastShotState, coffeeAddress: address)
        return nil
    }

    public func stopExtraction() {
        extractionController.manualStop()
        downlinkRecovery.onManualStopRequested(generation: coffeeSession.generation, nowMs: clock())
    }

    public func startPreheat(targetC: Int, profileId: String) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks preheat"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard let settings = coffeeSession.lastSettings, settings.studioMode else {
            return "Studio mode required for preheat"
        }
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .brewWait(tracker: brewPreparation, profileId: profileId, temperatureC: targetC)
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "Preheat already active or invalid target"
                : "Failed to persist preheat recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        let baselineSerial = coffeeSession.idleSerial
        coffeeSession.setBrewWait(
            celsius: targetC,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.brewPreparation.permitsWrite(token: token, requestedTargetC: targetC)
                    && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                let outcome = MachineWriteResult.apply(
                    token: token,
                    result: result,
                    request: .brewWait(tracker: self.brewPreparation, sampleSerial: baselineSerial)
                )
                if outcome == .failed {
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
                return self.brewPreparation.permitsCancelWrite(token: token, manualShotActive: false)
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

    public func enterSleep(cancelPreheatFirst: Bool) -> String? {
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard !shotRecovery.pending else {
            return "Unresolved shot blocks sleep"
        }
        if cancelPreheatFirst && brewPreparation.active {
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
                    return self.brewPreparation.permitsCancelWrite(token: token, manualShotActive: false)
                        && (owner == nil || self.machineWriteRecovery.owns(owner))
                },
                callback: { [weak self] result in
                    guard let self else { return }
                    _ = self.brewPreparation.cancelled(token: token, result: result)
                    if result.isSuccess {
                        guard !self.shotRecovery.pending,
                              owner == nil || self.machineWriteRecovery.owns(owner) else {
                            self.setLastMessage("Sleep aborted because recovery state changed")
                            return
                        }
                        if let owner {
                            _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                        }
                        self.brewPreparation.consumed()
                        self.restoredMachineWriteOrphan = false
                        if let sleepErr = self.dispatchSleepNow(address: address) {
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
        return dispatchSleepNow(address: address)
    }

    private func dispatchSleepNow(address: String) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved write blocks sleep"
        }
        let baselineSerial = coffeeSession.idleSerial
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
        coffeeSession.enterSleep(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.sleepNowTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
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
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func tareScale() -> String? {
        guard scaleControl.ready, scaleControl.capabilities.tare else {
            return "Scale not ready or tare unsupported"
        }
        scaleControl.tare(beforeDispatch: { true }, done: { [weak self] result in
            if case .failed(let reason) = result {
                self?.setLastMessage(reason)
            }
        })
        return nil
    }

    public func writeSetting(_ change: MachineSettingChange) -> String? {
        do {
            try change.validate()
        } catch {
            return error.localizedDescription
        }
        guard !shotRecovery.pending else {
            return "Unresolved shot blocks setting writes"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard MachineModeFirmwarePolicy.permits(change, firmware: coffeeSession.observedFirmware) else {
            return "Current firmware does not permit this mode"
        }
        guard !machineWriteRecovery.pending else {
            return "Unresolved write requires confirmation first"
        }
        let baselineSerial = coffeeSession.settingsSerial
        let registration = MachineWriteRegistration.begin(
            recovery: machineWriteRecovery,
            address: address,
            request: .setting(tracker: settingsTracker, change: change, sampleSerial: baselineSerial)
        )
        guard case .registered(let token) = registration else {
            return registration == .busy
                ? "Setting write already pending"
                : "Failed to persist setting recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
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
                    self.writeWatchdog.awaitReadback(token: token, request: .setting(self.settingsTracker)) { [weak self] _ in
                        self?.setLastMessage("Setting readback timed out")
                    }
                } else if outcome == .failed {
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func writeWeeklySleepSchedule(expected: WeeklySleepSchedule, target: WeeklySleepSchedule) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks schedule write"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        let firstSerial = coffeeSession.sleepFirstSerial
        let secondSerial = coffeeSession.sleepSecondSerial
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
                ? "Sleep schedule write already pending"
                : "Failed to persist sleep schedule recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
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
                        firstSerial: self.coffeeSession.sleepFirstSerial,
                        secondSerial: self.coffeeSession.sleepSecondSerial,
                        first: self.coffeeSession.sleepFirst,
                        second: self.coffeeSession.sleepSecond
                    )
                )
                if outcome == .waiting {
                    self.writeWatchdog.awaitReadback(token: token, request: .schedule(self.sleepScheduleTracker)) { [weak self] _ in
                        self?.setLastMessage("Sleep schedule readback timed out")
                    }
                } else if outcome == .confirmed {
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                } else if outcome == .failed {
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.setLastMessage(Self.failureDescription(result))
                }
            }
        )
        return nil
    }

    public func resetCupCount(expected: Int) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks cup reset"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        let baseSettings = coffeeSession.settingsSerial
        let baseIdle = coffeeSession.idleSerial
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
                ? "Cup reset already pending"
                : "Failed to persist cup reset recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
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
                    self.writeWatchdog.awaitReadback(token: token, request: .cupReset(self.cupResetTracker)) { [weak self] _ in
                        self?.setLastMessage("Cup reset readback timed out")
                    }
                } else if outcome == .failed {
                    _ = self.clearMachineWriteRecovery(owner: owner, matching: address)
                    self.setLastMessage(Self.failureDescription(result))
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
            || (isAnyMachineWriteBusy() && !onlyBrewClearFailed) {
            return "Operation still in progress; wait for completion or timeout"
        }

        let hasShotUnknown = extractionController.state == .outcomeUnknown
            || (restoredShotRecoveryOrphan && shotRecovery.pending)
            || (shotRecovery.pending && !activeShotOwnedByController)
        let hasWriteUnknown = computeGenuineUnknownWriteKind() != nil

        guard hasShotUnknown || hasWriteUnknown else {
            return "No unconfirmed outcome to clear"
        }

        let previousShotState = extractionController.state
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
                manualShotActive: false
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
            lastObservedStartSentAtMs = nil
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
            }
            if let token = cupResetTracker.unknownAcknowledgementToken() {
                _ = cupResetTracker.acknowledgeUnknown(token: token)
            }
            if let token = sleepNowTracker.unknownAcknowledgementToken() {
                _ = sleepNowTracker.acknowledgeUnknown(token: token)
            }
            if let token = sleepScheduleTracker.unknownAcknowledgementToken() {
                _ = sleepScheduleTracker.acknowledgeUnknown(token: token)
            }
            if brewPreparation.state == .unknown {
                brewPreparation.consumed()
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
                    isManualLeverActive: false,
                    canProbeNow: coffeeSession.canProbeDownlink
                )
                await executeDownlinkActions(settledActions)
            }
        }

        return writeClearError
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
        defer { shutdownInFlight = false }
        watchdogDeadlines.removeAll()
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
            downlinkRecovery.onCoffeeConnectedReady(
                generation: coffeeSession.generation,
                freshSettingsHandshake: coffeeSession.lastSettings != nil,
                uplinkOnlyDegraded: coffeeSession.downlinkUnresponsive
            )
        } else if newState == .disconnected || newState == .failed {
            MachineWriteDisconnection(
                settings: settingsTracker,
                cups: cupResetTracker,
                schedule: sleepScheduleTracker,
                sleep: sleepNowTracker,
                brew: brewPreparation
            ).apply(
                MachineWriteDisconnection.Samples(
                    settings: coffeeSession.settingsSerial,
                    cupSettings: coffeeSession.settingsSerial,
                    cupIdle: coffeeSession.idleSerial,
                    sleepFirst: coffeeSession.sleepFirstSerial,
                    sleepSecond: coffeeSession.sleepSecondSerial,
                    sleep: coffeeSession.idleSerial
                )
            )
            downlinkRecovery.onCoffeeDisconnectedOrFailed(
                generation: coffeeSession.generation,
                isExpectedReconnectTransition: expectedReconnectInFlight
            )
        }
    }

    private func handleScaleStateChanged(_ newState: DeviceState) {
        if newState == .disconnected || newState == .failed {
            scaleControl.disconnected()
            extractionController.scaleDisconnected()
        }
    }

    private func handleCoffeeFrame(_ frame: HoyiMessage, receivedAtMs: Int64) {
        lastCoffeeFrame = frame
        lastCoffeeAtMs = receivedAtMs
        switch frame {
        case .idle(let idle):
            lastAlarmBits = idle.alarmBits
            lastAlarmAtMs = receivedAtMs
            extractionController.machineFrame(frame, receivedAtMs: receivedAtMs)
            _ = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .idle(serial: coffeeSession.idleSerial, count: idle.cupCount),
                clearRecord: { self.clearMachineWriteRecovery() }
            )
            _ = OrdinaryWriteReadback.sleep(
                tracker: sleepNowTracker,
                recovery: machineWriteRecovery,
                serial: coffeeSession.idleSerial,
                sleepState: idle.sleepStateRaw,
                clearRecord: { self.clearMachineWriteRecovery() },
                publish: { _ in }
            )
            if brewPreparation.state == .waitingTemp {
                let comp = coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0
                let corrected = BrewPreparation.correctedTemperature(
                    rawHundredthsC: idle.brewTemperatureHundredthsC,
                    compensationTenthsC: comp
                )
                if brewPreparation.observe(sampleSerial: coffeeSession.idleSerial, correctedHundredthsC: corrected) {
                    if machineWriteRecovery.kind == .brewWait {
                        if !clearMachineWriteRecovery() {
                            brewRecoveryClearFailed = true
                            setLastMessage("Failed to clear preheat recovery marker")
                        }
                    }
                    restoredMachineWriteOrphan = false
                }
            }
        case .extraction:
            extractionController.machineFrame(frame, receivedAtMs: receivedAtMs)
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
        case .settings(let settings):
            _ = OrdinaryWriteReadback.settings(
                tracker: settingsTracker,
                recovery: machineWriteRecovery,
                serial: coffeeSession.settingsSerial,
                frame: settings,
                clearRecord: { self.clearMachineWriteRecovery() },
                publish: { _ in }
            )
            _ = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .settings(serial: coffeeSession.settingsSerial, count: settings.cupCount),
                clearRecord: { self.clearMachineWriteRecovery() }
            )
        case .sleepPart:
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
                firstSerial: coffeeSession.sleepFirstSerial,
                secondSerial: coffeeSession.sleepSecondSerial,
                first: coffeeSession.sleepFirst,
                second: coffeeSession.sleepSecond,
                clearRecord: { self.clearMachineWriteRecovery() },
                publish: { _ in }
            )
        }
    }

    private func handleScaleObservation(_ obs: ScaleObservation) {
        scaleSampleSerial &+= 1
        lastScaleObservation = obs
        scaleControl.sample(
            sampleSerial: scaleSampleSerial,
            hundredthsGram: obs.hundredthsGram,
            capturedAtMs: obs.receivedAtMs
        )
        extractionController.weight(obs)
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
}
