import Foundation
import HoyiBluetooth
import HoyiData
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

/// Immutable `Sendable` telemetry & recovery snapshot projected from `@HoyiSessionActor`
/// back to `@MainActor AppShellStore`.
struct LiveRuntimeSnapshot: Sendable {
    let nowMs: Int64
    let coffeeState: DeviceState
    let coffeeAddress: String?
    let scaleState: DeviceState
    let scaleAddress: String?
    let scaleProtocolId: String?
    let scaleCapabilities: ScaleCapabilities?
    let scaleObservation: ScaleObservation?
    let coffeeFrame: HoyiMessage?
    let coffeeAtMs: Int64?
    let alarmBits: UInt16?
    let alarmAtMs: Int64?
    let settings: CoffeeSettings?
    let settingsAtMs: Int64?
    let sleepSchedule: WeeklySleepSchedule?
    let sleepRaw: Int?
    let correctedTempHundredthsC: Int?
    let shotState: ExtractionState
    let brewPreparationState: BrewPreparation.State
    let preheatTargetC: Int?
    let downlinkUnresponsive: Bool
    let startUnresponsive: Bool
    let reconnectedNotice: Bool
    let machineWriteRecoveryKind: MachineWriteRecoveryState.Kind?
    let shotRecoveryPending: Bool
    let preheatRecoveryUnknown: Bool
    let tareStatus: StandaloneTare.State
    let lastStopReason: StopReason?
    let lastMessage: String?
}

/// Owns the live BLE runtime on `@HoyiSessionActor`:
/// - `DeviceSession` (coffee + scale) paired with `MonotonicGattDriverBridge`
/// - `CentralManagerCoordinator` single-owner arbitration & scan leases
/// - `CoffeeSessionControl`, `ScaleSessionControl`, and `ExtractionController`
/// - Two-phase durable recovery barriers under `<sandbox>/live/recovery/`
/// - `BrewPreparation`, `CoffeeDownlinkRecovery`, and all 4 write readback trackers
///
/// Only immutable `Sendable` snapshots cross back to `@MainActor`.
@HoyiSessionActor
final class LiveRuntimeBridge {
    private let clock: @Sendable () -> Int64
    private let wallClock: @Sendable () -> WallClockDateTime
    private let backend: any BLECentralBackend
    private let traceStore: TraceStore?
    private let allowedStartFrames: Set<String>
    let coordinator: CentralManagerCoordinator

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
    private var activeShotRecoveryOwner: RecoveryOwnership?
    private var lastMessage: String?

    init(
        recoveryDirectory: URL,
        traceStore: TraceStore?,
        allowedStartFrames: Set<String>,
        backend: any BLECentralBackend = CoreBluetoothCentralBackend(),
        clock: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) }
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
        self.coordinator = CentralManagerCoordinator(backend: backend, traceStore: traceStore)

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

        self.coffeeDriverBridge = MonotonicGattDriverBridge { events in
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
        self.scaleDriverBridge = MonotonicGattDriverBridge { events in
            CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: BookooScaleProtocolAdapter,
                managesCentralScanning: false,
                clock: clock,
                traceStore: traceStore,
                events: events
            )
        }

        if self.machineWriteRecovery.kind == .brewWait {
            _ = self.brewPreparation.restoreUnknown()
        }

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
        let backend = self.backend
        let clock = self.clock
        let traceStore = self.traceStore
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
    }

    // MARK: - Periodic Tick & Snapshot Projection

    func tick() async -> LiveRuntimeSnapshot {
        coffeeSession.tick()
        scaleSession.tick()
        scaleControl.tick()
        extractionController.tick()

        let now = clock()
        let isAwakeIdle: Bool
        if let idle = coffeeSession.lastIdle,
           TelemetryFreshness.isFresh(atMs: coffeeSession.lastIdleAtMs, nowMs: now),
           idle.sleepStateRaw == 0 {
            isAwakeIdle = true
        } else {
            isAwakeIdle = false
        }
        _ = downlinkRecovery.tick(
            nowMs: now,
            coffeeState: coffeeSession.state,
            generation: coffeeSession.generation,
            shotState: extractionController.state,
            isMachineAwakeIdle: isAwakeIdle,
            isManualLeverActive: false,
            canProbeNow: coffeeSession.canProbeDownlink
        )

        if extractionController.state != lastShotState {
            lastShotState = extractionController.state
            await coordinator.updateExtractionState(lastShotState, coffeeAddress: coffeeSession.address)
            if lastShotState == .endedObserved, let owner = activeShotRecoveryOwner {
                _ = shotRecovery.clear(owner: owner, matching: coffeeSession.address)
                activeShotRecoveryOwner = nil
            }
        }

        return makeSnapshot(nowMs: now)
    }

    func snapshot() -> LiveRuntimeSnapshot {
        makeSnapshot(nowMs: clock())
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
            machineWriteRecoveryKind: machineWriteRecovery.kind,
            shotRecoveryPending: shotRecovery.pending,
            preheatRecoveryUnknown: brewPreparation.state == .unknown || machineWriteRecovery.kind == .brewWait,
            tareStatus: standaloneTare.state,
            lastStopReason: extractionController.stopReason,
            lastMessage: lastMessage
        )
    }

    // MARK: - Connection Management (Strict Monotonic Generations + Keychain Auth)

    func connectCoffee(address: String, password: String) async throws {
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw SessionError.invalidArgument("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionController.state,
            originalAddress: coffeeSession.address,
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }

        let auth = CoffeeAuthentication(time: wallClock(), password: password)
        _ = try auth.encode() // Validate 6-digit ASCII password before disturbing any live session.

        downlinkRecovery.onTargetDevice(identity.canonical)
        let expectedDriverGen = coffeeDriverBridge.highestIssuedGeneration &+ 1
        if let activeDriver = coffeeDriverBridge.activeTransportDriver {
            try await coordinator.attachCoffeeDriver(
                activeDriver,
                address: identity.canonical,
                generation: expectedDriverGen
            )
        }
        try coffeeSession.connect(address: identity.canonical, authentication: auth)
        await coordinator.notifyDriverWaitingForScanIfNeeded()
        lastMessage = nil
    }

    func disconnectCoffee() async throws {
        guard DeviceConnectionGate.mayDisconnect(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        coffeeSession.disconnect()
        try await coordinator.disconnectCoffee()
    }

    func connectScale(address: String, protocolId: String) async throws {
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayChangeScale(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        guard let adapter = ScaleAdapterRegistry.adapter(id: protocolId) else {
            throw BluetoothCoordinatorError.unknownScaleProtocol(protocolId)
        }

        // Rebuild scale session with matching adapter while preserving strictly monotonic driver generation/token.
        try rebuildScalePipeline(adapter: adapter, protocolId: protocolId)

        let expectedDriverGen = scaleDriverBridge.highestIssuedGeneration &+ 1
        if let activeDriver = scaleDriverBridge.activeTransportDriver {
            try await coordinator.attachScaleDriver(
                activeDriver,
                address: identity.canonical,
                protocolId: protocolId,
                generation: expectedDriverGen
            )
        }
        try scaleSession.connect(address: identity.canonical)
        await coordinator.notifyDriverWaitingForScanIfNeeded()
        lastMessage = nil
    }

    func disconnectScale() async throws {
        guard DeviceConnectionGate.mayDisconnect(state: extractionController.state) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionController.state)
        }
        scaleSession.disconnect()
        try await coordinator.disconnectScale()
    }

    // MARK: - Guarded Control Operations

    func startExtraction(profile: CurveProfile) async -> String? {
        if shotRecovery.pending || machineWriteRecovery.pending {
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
            return "Extraction start rejected by safety gate"
        }
        await coordinator.updateExtractionState(extractionController.state, coffeeAddress: address)
        return nil
    }

    func stopExtraction() {
        extractionController.manualStop()
        downlinkRecovery.onManualStopRequested(generation: coffeeSession.generation, nowMs: clock())
    }

    func startPreheat(targetC: Int, profileId: String) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks preheat"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        guard let settings = coffeeSession.lastSettings, settings.studioMode else {
            return "Studio mode required for preheat"
        }
        guard let token = brewPreparation.begin(profile: profileId, target: targetC) else {
            return "Preheat already active or invalid target"
        }
        guard machineWriteRecovery.arm(kind: .brewWait, address: address) else {
            brewPreparation.consumed()
            return "Failed to persist preheat recovery marker"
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
                _ = self.brewPreparation.written(token: token, result: result, sampleSerial: baselineSerial)
                if Self.didDefinitelyNotExecute(result) {
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                    self.brewPreparation.consumed()
                }
            }
        )
        return nil
    }

    func cancelPreheat() -> String? {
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
        let existingOwner = machineWriteRecovery.kind == .brewWait ? machineWriteRecovery.captureOwnership() : nil
        let owner: RecoveryOwnership?
        if let existingOwner {
            owner = existingOwner
        } else if machineWriteRecovery.arm(kind: .brewWait, address: address) {
            owner = machineWriteRecovery.captureOwnership()
        } else {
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
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                    self.brewPreparation.consumed()
                }
            }
        )
        return nil
    }

    func enterSleep(cancelPreheatFirst: Bool) -> String? {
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
            let owner = machineWriteRecovery.kind == .brewWait ? machineWriteRecovery.captureOwnership() : nil
            coffeeSession.setBrewWait(
                celsius: 0,
                beforeDispatch: { [weak self] in
                    guard let self else { return false }
                    return self.brewPreparation.permitsCancelWrite(token: token, manualShotActive: false)
                },
                callback: { [weak self] result in
                    guard let self else { return }
                    _ = self.brewPreparation.cancelled(token: token, result: result)
                    if result.isSuccess {
                        if let owner {
                            _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                        }
                        self.brewPreparation.consumed()
                        _ = self.dispatchSleepNow(address: address)
                    } else {
                        self.lastMessage = "Cancel preheat failed before sleep"
                    }
                }
            )
            return nil
        }
        return dispatchSleepNow(address: address)
    }

    private func dispatchSleepNow(address: String) -> String? {
        guard !machineWriteRecovery.pending else {
            return "Unresolved write blocks sleep"
        }
        guard let token = sleepNowTracker.begin() else {
            return "Sleep command already pending"
        }
        guard machineWriteRecovery.arm(kind: .sleepNow, address: address) else {
            return "Failed to persist sleep recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        let baselineSerial = coffeeSession.idleSerial
        coffeeSession.enterSleep(
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.sleepNowTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                _ = self.sleepNowTracker.written(token: token, result: result, sampleSerial: baselineSerial)
                if Self.didDefinitelyNotExecute(result) {
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                }
            }
        )
        return nil
    }

    func tareScale() -> String? {
        guard scaleControl.ready, scaleControl.capabilities.tare else {
            return "Scale not ready or tare unsupported"
        }
        scaleControl.tare(beforeDispatch: { true }, done: { [weak self] result in
            if case .failed(let reason) = result {
                self?.lastMessage = reason
            }
        })
        return nil
    }

    func writeSetting(_ change: MachineSettingChange) -> String? {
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
        guard let token = settingsTracker.begin(change) else {
            return "Setting write already pending"
        }
        guard machineWriteRecovery.arm(kind: .setting, address: address) else {
            return "Failed to persist setting recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        let baselineSerial = coffeeSession.settingsSerial
        coffeeSession.writeSetting(
            change,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.settingsTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                _ = self.settingsTracker.written(token: token, result: result, sampleSerial: baselineSerial)
                if Self.didDefinitelyNotExecute(result) {
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                }
            }
        )
        return nil
    }

    func writeWeeklySleepSchedule(expected: WeeklySleepSchedule, target: WeeklySleepSchedule) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks schedule write"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        let firstSerial = coffeeSession.sleepFirstSerial
        let secondSerial = coffeeSession.sleepSecondSerial
        guard let token = sleepScheduleTracker.begin(
            schedule: target,
            firstSerial: firstSerial,
            secondSerial: secondSerial
        ) else {
            return "Sleep schedule write already pending"
        }
        guard machineWriteRecovery.arm(kind: .sleepSchedule, address: address) else {
            return "Failed to persist sleep schedule recovery marker"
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
                _ = self.sleepScheduleTracker.written(
                    token: token,
                    result: result,
                    firstSerial: self.coffeeSession.sleepFirstSerial,
                    secondSerial: self.coffeeSession.sleepSecondSerial,
                    first: self.coffeeSession.sleepFirst,
                    second: self.coffeeSession.sleepSecond
                )
                if Self.didDefinitelyNotExecute(result) {
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                }
            }
        )
        return nil
    }

    func resetCupCount(expected: Int) -> String? {
        guard !shotRecovery.pending, !machineWriteRecovery.pending else {
            return "Unresolved recovery state blocks cup reset"
        }
        guard let address = coffeeSession.address, coffeeSession.state == .ready else {
            return "Coffee machine not ready"
        }
        let token: UInt64?
        do {
            token = try cupResetTracker.begin(count: expected)
        } catch {
            return error.localizedDescription
        }
        guard let token else {
            return "Cup reset already pending"
        }
        guard machineWriteRecovery.arm(kind: .cupReset, address: address) else {
            return "Failed to persist cup reset recovery marker"
        }
        let owner = machineWriteRecovery.captureOwnership()
        let baseSettings = coffeeSession.settingsSerial
        let baseIdle = coffeeSession.idleSerial
        coffeeSession.resetCupCount(
            expectedCount: expected,
            beforeDispatch: { [weak self] in
                guard let self else { return false }
                return self.cupResetTracker.permitsWrite(token: token) && self.machineWriteRecovery.owns(owner)
            },
            callback: { [weak self] result in
                guard let self else { return }
                _ = self.cupResetTracker.written(
                    token: token,
                    result: result,
                    settingsSerial: baseSettings,
                    idleSerial: baseIdle
                )
                if Self.didDefinitelyNotExecute(result) {
                    _ = self.machineWriteRecovery.clear(owner: owner, matching: address)
                }
            }
        )
        return nil
    }

    private static func didDefinitelyNotExecute(_ result: GattOperationResult) -> Bool {
        switch result {
        case .failed, .rejectedBeforeDispatch, .cancelled:
            return true
        case .succeeded, .unknown:
            return false
        }
    }

    func acknowledgeUnknownOutcome() -> String? {
        if shotRecovery.pending {
            if let block = ShotRecoveryGate.clearBlock(
                recovery: shotRecovery,
                address: coffeeSession.address,
                coffeeState: coffeeSession.state,
                frame: lastCoffeeFrame,
                receivedAtMs: lastCoffeeAtMs,
                nowMs: clock(),
                shot: extractionController.state,
                manualShotActive: false
            ) {
                return block.rawValue
            }
            guard shotRecovery.clear() else {
                return "Failed to clear shot recovery marker"
            }
            activeShotRecoveryOwner = nil
        }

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
        if machineWriteRecovery.pending {
            guard machineWriteRecovery.clear() else {
                return "Failed to clear machine write recovery marker"
            }
        }
        return nil
    }

    func dismissReconnectedNotice() {
        downlinkRecovery.dismissReconnectedNotice()
    }

    func shutdown() async {
        coffeeSession.disconnect()
        scaleSession.disconnect()
        try? await coordinator.close()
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
            settingsTracker.disconnected(sampleSerial: coffeeSession.settingsSerial)
            cupResetTracker.disconnected(settingsSerial: coffeeSession.settingsSerial, idleSerial: coffeeSession.idleSerial)
            sleepNowTracker.disconnected(sampleSerial: coffeeSession.idleSerial)
            sleepScheduleTracker.disconnected(
                firstSerial: coffeeSession.sleepFirstSerial,
                secondSerial: coffeeSession.sleepSecondSerial
            )
            brewPreparation.disconnected()
            downlinkRecovery.onCoffeeDisconnectedOrFailed(
                generation: coffeeSession.generation,
                isExpectedReconnectTransition: false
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
            extractionController.machineIdle()
            _ = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .idle(serial: coffeeSession.idleSerial, count: idle.cupCount)
            )
            _ = OrdinaryWriteReadback.sleep(
                tracker: sleepNowTracker,
                recovery: machineWriteRecovery,
                serial: coffeeSession.idleSerial,
                sleepState: idle.sleepStateRaw,
                publish: { _ in }
            )
            if brewPreparation.state == .waitingTemp {
                let comp = coffeeSession.lastSettings?.brewCompensationTenthsC ?? 0
                let corrected = BrewPreparation.correctedTemperature(
                    rawHundredthsC: idle.brewTemperatureHundredthsC,
                    compensationTenthsC: comp
                )
                _ = brewPreparation.observe(sampleSerial: coffeeSession.idleSerial, correctedHundredthsC: corrected)
            }
        case .extraction:
            extractionController.machineFrame(frame, receivedAtMs: receivedAtMs)
            _ = downlinkRecovery.onExtractionTelemetryObserved(
                generation: coffeeSession.generation,
                atMs: receivedAtMs
            )
        case .settings(let settings):
            _ = OrdinaryWriteReadback.settings(
                tracker: settingsTracker,
                recovery: machineWriteRecovery,
                serial: coffeeSession.settingsSerial,
                frame: settings,
                publish: { _ in }
            )
            _ = CupResetReadback.observe(
                tracker: cupResetTracker,
                recovery: machineWriteRecovery,
                sample: .settings(serial: coffeeSession.settingsSerial, count: settings.cupCount)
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
}
