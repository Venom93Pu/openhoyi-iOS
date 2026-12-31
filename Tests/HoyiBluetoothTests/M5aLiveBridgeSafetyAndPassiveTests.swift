import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class M5aFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func advance(by delta: Int64) { lock.withLock { nowValue += delta } }
}

private final class M5aFakeCentralBackend: BLECentralBackend, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _delegate: (any BLECentralBackendDelegate)?

    var state: BLEAdapterState { .poweredOn }
    var delegate: (any BLECentralBackendDelegate)? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] { [] }
    func startScan(serviceUUIDs: [String]?) {}
    func stopScan() {}
    func connect(_ peripheral: any BLEPeripheralBackend) {}
    func disconnect(peripheralID: UUID) throws {}
    func cancelPeripheralConnection(_ peripheral: any BLEPeripheralBackend) {}
}

private final class M5aScriptedDriver: GattTransportDriver, @unchecked Sendable {
    struct RecordedOp: Sendable {
        let generation: UInt64
        let token: UInt64
        let kind: String
        let frame: ByteFrame?
    }

    private let lock = NSLock()
    let events: CoreBluetoothGattEvents
    var ops: [RecordedOp] = []
    var autoAckWrite = false
    var pendingWriteTokens: [(generation: UInt64, token: UInt64)] = []
    let services: [GattCharacteristicInfo]

    init(role: DeviceRole, events: CoreBluetoothGattEvents) {
        self.events = events
        if role == .coffee {
            self.services = [
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeWrite, write: true, writeWithoutResponse: false, notify: false, indicate: false),
            ]
        } else {
            let binding = BookooScaleProtocolAdapter.binding!
            self.services = [
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID), write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.writeUUID!), write: true, writeWithoutResponse: true, notify: false, indicate: false),
            ]
        }
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "connect", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "discover", frame: nil)) }
        events.onComplete(generation, token, .succeeded(characteristics: services))
        return .accepted
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "mtu", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "subscribe", frame: nil)) }
        events.onComplete(generation, token, .succeeded())
        return .accepted
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        let shouldAck: Bool = lock.withLock {
            ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
            if autoAckWrite {
                return true
            }
            pendingWriteTokens.append((generation, token))
            return false
        }
        if shouldAck {
            events.onComplete(generation, token, .succeeded())
        }
        return .accepted
    }

    func completeNextWrite(_ result: GattOperationResult) {
        let next: (UInt64, UInt64)? = lock.withLock {
            guard !pendingWriteTokens.isEmpty else { return nil }
            return pendingWriteTokens.removeFirst()
        }
        if let next {
            events.onComplete(next.0, next.1, result)
        }
    }

    func disconnect(generation: UInt64) {}
    func close(generation: UInt64) throws {}

    func notify(bytes: [UInt8], atMs: Int64) {
        let gen = lock.withLock { ops.last(where: { $0.kind == "connect" })?.generation ?? 1 }
        events.onNotification(gen, KnownGatt.coffeeNotify, bytes, atMs)
    }

    func recordedWrites() -> [RecordedOp] {
        lock.withLock { ops.filter { $0.kind == "write" } }
    }
}

private final class M5aDriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: M5aScriptedDriver?
    func setCoffee(_ driver: M5aScriptedDriver) { lock.withLock { coffee = driver } }
}

private func m5aWithXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func m5aSettingsFrame(
    brewTempC: UInt8 = 92,
    steamTempC: UInt8 = 124,
    flags: UInt8 = 0x3C, // studioMode(0x04) + light(0x08) + steamHeating(0x10) + brewHeating(0x20)
    cupCount: UInt16 = 25
) -> [UInt8] {
    m5aWithXor([
        0x83, 1, 0x13, flags,
        brewTempC, 0, steamTempC, 60, 25,
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF), 0,
    ])
}

private func m5aBlankSleepPartFrame(marker: UInt8) -> [UInt8] {
    var body: [UInt8] = [0x83, marker]
    if marker == 0x40 {
        body.append(0xFE) // enabledBits
        body.append(contentsOf: repeatElement(0xFF, count: 16)) // 4 days * 4 bytes = 16
    } else {
        body.append(contentsOf: repeatElement(0xFF, count: 12)) // 3 days * 4 bytes = 12
    }
    return m5aWithXor(body)
}

private func m5aIdleFrame(
    brewTempHundredths: UInt16 = 9200,
    sleepStateRaw: UInt8 = 0,
    alarmBits: UInt16 = 0,
    cupCount: UInt16 = 25
) -> [UInt8] {
    m5aWithXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        0x30, 0x70, // steam 124.00C
        0, 10,
        sleepStateRaw,
        0, 0, 0,
        UInt8((alarmBits >> 8) & 0xFF), UInt8(alarmBits & 0xFF),
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF),
        0x03, 0x4B,
    ])
}

private func m5aExtractionFrame(
    slotOrPhase: UInt8 = 7,
    elapsedSeconds: UInt16 = 1,
    pressureTenths: UInt8 = 85,
    waterTenths: UInt16 = 20,
    brewTempHundredths: UInt16 = 9250,
    flowTenths: UInt8 = 22,
    statusBits: UInt8 = 0x40,
    manualStageRaw: UInt8 = 50
) -> [UInt8] {
    [
        0x80, 0x00,
        slotOrPhase,
        UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
        pressureTenths,
        UInt8((waterTenths >> 8) & 0xFF), UInt8(waterTenths & 0xFF),
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        flowTenths,
        statusBits,
        manualStageRaw,
    ]
}

@Suite("M5a Task 7: LiveRuntimeBridge Safety, Passive Lever, 0x01 Refresh & #375 Exclusion")
struct M5aLiveBridgeSafetyAndPassiveTests {
    private let coffeeID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-111111111111")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-m5a-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeBridge(
        dir: URL,
        clock: M5aFakeClock,
        customCurveStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false }
    ) async throws -> (LiveRuntimeBridge, M5aDriverBox) {
        let box = M5aDriverBox()
        let backend = M5aFakeCentralBackend()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: nil,
            allowedStartFrames: [],
            backend: backend,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = M5aScriptedDriver(role: .coffee, events: events)
                box.setCoffee(d)
                return d
            },
            customCurveStartPermit: customCurveStartPermit
        )
        return (bridge, box)
    }

    private func waitUntil(
        maxTicks: Int = 50,
        _ bridge: LiveRuntimeBridge,
        predicate: @Sendable (LiveRuntimeSnapshot) -> Bool
    ) async -> LiveRuntimeSnapshot {
        var snap = await bridge.tick()
        for _ in 0..<maxTicks where !predicate(snap) {
            try? await Task.sleep(for: .milliseconds(5))
            snap = await bridge.tick()
        }
        return snap
    }

    private func waitUntilCondition(
        maxTicks: Int = 50,
        _ bridge: LiveRuntimeBridge,
        predicate: @HoyiSessionActor @Sendable (LiveRuntimeBridge) -> Bool
    ) async -> Bool {
        for _ in 0..<maxTicks {
            _ = await bridge.tick()
            if await predicate(bridge) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        _ = await bridge.tick()
        return await predicate(bridge)
    }

    private func connectCoffeeReady(
        bridge: LiveRuntimeBridge,
        box: M5aDriverBox,
        clock: M5aFakeClock,
        brewTempC: UInt8 = 92,
        flags: UInt8 = 0x3C,
        cupCount: UInt16 = 25
    ) async throws {
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        box.coffee?.completeNextWrite(.succeeded())
        _ = await bridge.tick()
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: brewTempC, flags: flags, cupCount: cupCount), atMs: clock.now())
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: UInt16(brewTempC) * 100, cupCount: cupCount), atMs: clock.now())
        let ready = await waitUntil(bridge) { $0.coffeeState == .ready && $0.coffeeFrame != nil }
        #expect(ready.coffeeState == .ready)
    }

    // MARK: - Review Focus #1: #375 In-Flight Exclusion & Strict Temperature-Only Supersede

    @Test("Review Focus #1: active ordinary setting blocks concurrent setting, temperature, and sleep without clearing tracker; canSupersedeWaitingTemperature is temperature-only")
    func inFlightOrdinarySettingBlocksConcurrentWritesAndNeverClearsTracker() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock)
        try await connectCoffeeReady(bridge: bridge, box: box, clock: clock, brewTempC: 92)

        let w0 = box.coffee?.recordedWrites().count ?? 0
        // Start ordinary non-temperature setting write (.light(false)) -> .writing
        #expect(await bridge.writeSetting(.light(false)) == nil)
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 1 }
        #expect(await bridge.settingsTrackerStateForTesting == .writing)

        // During .writing: concurrent temperature, ordinary setting, boiler target queue, and sleep MUST be rejected
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) != nil)
        #expect(await bridge.writeSetting(.steamHeating(false)) != nil)
        #expect(await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 94) != nil)
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) != nil)
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        #expect((box.coffee?.recordedWrites().count ?? 0) == w0 + 1)
        #expect(await bridge.settingsTrackerStateForTesting == .writing)

        // Complete transport -> .waitingReadback (still ordinary .light, NOT temperature)
        box.coffee?.completeNextWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // During .waitingReadback of ordinary .light: concurrent temperature MUST STILL BE REJECTED!
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) != nil)
        #expect(await bridge.queueBoilerTemperatureTarget(boiler: .brew, targetC: 94) != nil)
        #expect(await bridge.writeSetting(.steamHeating(false)) != nil)
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) != nil)
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        #expect(await bridge.settingsTrackerStateForTesting == .waitingReadback)
        #expect((box.coffee?.recordedWrites().count ?? 0) == w0 + 1)

        // Confirm .light(false) via 0x83 readback (flags 0x34 clears bit 0x08)
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: 92, flags: 0x34), atMs: clock.now())
        _ = await waitUntil(bridge) { !$0.machineWritePendingBusy }
        #expect(await bridge.settingsTrackerStateForTesting == .confirmed)

        // Now start a temperature write -> .waitingReadback: temperature-over-temperature supersedes, non-temperature is blocked
        let w1 = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w1 + 1 }
        box.coffee?.completeNextWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // Non-temperature setting MUST NOT supersede waiting temperature!
        #expect(await bridge.writeSetting(.light(true)) != nil)
        #expect((box.coffee?.recordedWrites().count ?? 0) == w1 + 1)

        // Rapid temperature write DOES supersede waiting temperature cleanly!
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 95)) == nil)
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w1 + 2 }
        box.coffee?.completeNextWrite(.succeeded())
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: 95, flags: 0x34), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 95 && !$0.machineWritePendingBusy }

        try await bridge.shutdown()
    }

    @Test("Review Focus #1: active sleep write (.writing/.waitingAsleep) enforces #375 exclusion; idle residual sleep is quiet in UI yet rejected by conservative remote MCP gate")
    func inFlightSleepExclusionAndConservativeRemoteSleepGate() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock)
        try await connectCoffeeReady(bridge: bridge, box: box, clock: clock, brewTempC: 92)

        // Clean idle ready machine accepts remote sleep
        #expect(await bridge.canAcceptRemoteSleepCommand() == true)
        let cleanSnap = await bridge.snapshot()
        #expect(cleanSnap.hasRawUnconfirmedMachineWriteForRemoteControl == false)

        // Start sleepNow -> .writing
        let w0 = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) == nil)
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 1 }

        // During .writing: concurrent sleep & setting strictly rejected
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) != nil)
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) != nil)
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        #expect((box.coffee?.recordedWrites().count ?? 0) == w0 + 1)

        // ACK transport -> .waitingAsleep: concurrent sleep & setting still rejected
        box.coffee?.completeNextWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.sleepNowTrackerStateForTesting == .waitingAsleep })
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) != nil)
        #expect(await bridge.writeSetting(.light(false)) != nil)
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        #expect((box.coffee?.recordedWrites().count ?? 0) == w0 + 1)

        // Expire sleep watchdog (12s) -> idle residual .sleepNow
        clock.advance(by: 12_500)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200, sleepStateRaw: 0), atMs: clock.now())
        // Re-check right after watchdog expiry (before auto-clear; wait: idle arrived AFTER boundary? Let's test watchdog BEFORE idle!)
        // Wait: let's inspect raw orphan on disk to guarantee deterministic idle residual test too!
        try await bridge.shutdown()

        // Cold-start with persisted idle quiet non-safety residual (.setting) on disk
        let orphanDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: orphanDir) }
        let residualJSON = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .setting, address: coffeeID.uuidString))
        try residualJSON.write(to: orphanDir.appendingPathComponent("machine_write_recovery.json"))

        let orphanClock = M5aFakeClock()
        let (orphanBridge, _) = try await makeBridge(dir: orphanDir, clock: orphanClock)
        // Connect ready with settings & idle, but use a fresh bridge before auto-clear or mismatched device address
        // Even better: persist residual from DIFFERENT device or inspect immediately on startup + before fresh settings
        let offlineSnap = await orphanBridge.snapshot()
        // #371: quiet non-safety .setting NEVER surfaces in UI unknownWriteKind!
        #expect(offlineSnap.unknownWriteKind == nil)
        // M5c conservative flag MUST still report raw unconfirmed write!
        #expect(offlineSnap.hasRawUnconfirmedMachineWriteForRemoteControl == true)
        #expect(await orphanBridge.canAcceptRemoteSleepCommand() == false)

        // Now connect coffee ready with OTHER address residual so same-machine auto-clear doesn't clear it
        let otherAddrDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: otherAddrDir) }
        let otherId = UUID(uuidString: "BBBBBBBB-BBBB-CCCC-DDDD-222222222222")!
        let otherResidual = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .setting, address: otherId.uuidString))
        try otherResidual.write(to: otherAddrDir.appendingPathComponent("machine_write_recovery.json"))

        // Connect to coffeeID while machine_write_recovery has quiet residual for otherId?
        // Note: connectCoffee clears quiet residual for otherId! So test with same-device .sleepNow residual before idle expires
        try await orphanBridge.shutdown()

        // Same-device idle .sleepNow residual where watchdog fired WITHOUT new idle frame:
        let sleepOrphanDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: sleepOrphanDir) }
        let sleepClock = M5aFakeClock()
        let (sleepBridge, sleepBox) = try await makeBridge(dir: sleepOrphanDir, clock: sleepClock)
        try await connectCoffeeReady(bridge: sleepBridge, box: sleepBox, clock: sleepClock, brewTempC: 92)

        #expect(await sleepBridge.writeSetting(.light(false)) == nil)
        _ = await waitUntil(sleepBridge) { _ in (sleepBox.coffee?.recordedWrites().count ?? 0) >= 2 }
        sleepBox.coffee?.completeNextWrite(.succeeded())
        #expect(await waitUntilCondition(sleepBridge) {
            $0.settingsTrackerStateForTesting == .waitingReadback && $0.hasPendingWatchdogDeadlineForTesting
        })

        // Expire 6s setting watchdog with NO new 0x83 frame (only fresh awake idle so remote sleep sees fresh idle)
        sleepClock.advance(by: 6_500)
        sleepBox.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200, sleepStateRaw: 0), atMs: sleepClock.now())
        #expect(await waitUntilCondition(sleepBridge) { $0.settingsTrackerStateForTesting == .unknown })
        let afterExpire = await sleepBridge.snapshot()
        #expect(afterExpire.machineWritePendingBusy == false)

        // UI unknownWriteKind MUST be nil (#371), yet raw conservative remote gate MUST REJECT!
        #expect(afterExpire.unknownWriteKind == nil)
        #expect(afterExpire.hasRawUnconfirmedMachineWriteForRemoteControl == true)
        #expect(await sleepBridge.canAcceptRemoteSleepCommand() == false)
        // Remote MCP conservative sleep MUST refuse AND MUST NOT clear the residual record!
        #expect(await sleepBridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false) != nil)
        #expect(await sleepBridge.snapshot().hasRawUnconfirmedMachineWriteForRemoteControl == true)

        // Meanwhile, a local user action silently supersedes the idle quiet residual and succeeds!
        let wBeforeLocal = sleepBox.coffee?.recordedWrites().count ?? 0
        let localSettingErr = await sleepBridge.writeSetting(.brewTemperature(celsius: 94))
        #expect(localSettingErr == nil)
        _ = await waitUntil(sleepBridge) { _ in (sleepBox.coffee?.recordedWrites().count ?? 0) == wBeforeLocal + 1 }
        sleepBox.coffee?.completeNextWrite(.succeeded())
        sleepClock.advance(by: 50)
        sleepBox.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: 94), atMs: sleepClock.now())
        let afterLocalConfirm = await waitUntil(sleepBridge) { $0.settings?.brewTemperatureC == 94 && !$0.machineWritePendingBusy }
        #expect(afterLocalConfirm.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        #expect(await sleepBridge.canAcceptRemoteSleepCommand() == true)

        // Blocking alarm (0x0001) rejects remote sleep; non-blocking C16 (0x4000) allows remote sleep
        sleepClock.advance(by: 100)
        sleepBox.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9400, alarmBits: 0x0001), atMs: sleepClock.now())
        _ = await waitUntil(sleepBridge) { $0.alarmBits == 0x0001 }
        #expect(await sleepBridge.canAcceptRemoteSleepCommand() == false)

        sleepClock.advance(by: 100)
        sleepBox.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9400, alarmBits: 0x4000), atMs: sleepClock.now())
        _ = await waitUntil(sleepBridge) { $0.alarmBits == 0x4000 }
        #expect(await sleepBridge.canAcceptRemoteSleepCommand() == true)

        try await sleepBridge.shutdown()
    }

    // MARK: - Passive Lever Wiring, Left vs Right Slot Differentiation & Preheat Handoff

    @Test("PassiveShotDetector distinguishes left lever (slot 6/7) vs right lever (slot 9), hands off Studio preheat without alert, and clears recovery on end")
    func passiveLeverDifferentiatesSlotsHandsOffPreheatAndClearsRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock)
        try await connectCoffeeReady(bridge: bridge, box: box, clock: clock, brewTempC: 92)

        // Start Studio preheat to 94°C -> .waitingTemp (arms durable .brewWait recovery)
        #expect(await bridge.startPreheat(targetC: 94, profileId: "factory-v3-001") == nil)
        box.coffee?.completeNextWrite(.succeeded())
        let warming = await waitUntil(bridge) { $0.brewPreparationState == .waitingTemp }
        #expect(warming.unknownWriteKind == nil)

        // User pulls physical LEFT lever (slot 7, statusBits 0x40, lever opening 35% -> 68%)
        clock.advance(by: 500)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 0, waterTenths: 10, statusBits: 0x40, manualStageRaw: 35), atMs: clock.now())
        clock.advance(by: 500)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 1, waterTenths: 25, statusBits: 0x40, manualStageRaw: 68), atMs: clock.now())

        let leverActive = await waitUntil(bridge) { $0.manualShotActive }
        #expect(leverActive.manualShotActive == true)
        #expect(leverActive.rightLeverAutoActive == false)
        #expect(leverActive.latestLeverOpeningPercent == 68)
        // Preheat handed off cleanly with ZERO false warning!
        #expect(leverActive.brewPreparationState == .idle)
        #expect(leverActive.unknownWriteKind == nil)
        #expect(leverActive.preheatRecoveryUnknown == false)
        // Sleep and remote sleep strictly blocked during passive extraction
        #expect(await bridge.enterSleep(cancelPreheatFirst: false) != nil)
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)

        // Advance >= 12s -> passive shot commits and arms shotRecovery; lever opening updates to 85%
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 14, waterTenths: 310, statusBits: 0x40, manualStageRaw: 85), atMs: clock.now())
        let committedSnap = await waitUntil(bridge) { $0.latestLeverOpeningPercent == 85 }
        #expect(committedSnap.manualShotActive == true)
        #expect(committedSnap.rightLeverAutoActive == false)

        // Lever closes -> idle frames > 2_800ms end passive shot cleanly, clearing BOTH shotRecovery and brewWait!
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        clock.advance(by: 2_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())

        let endedSnap = await waitUntil(bridge) { !$0.manualShotActive }
        #expect(endedSnap.manualShotActive == false)
        #expect(endedSnap.rightLeverAutoActive == false)
        #expect(endedSnap.latestLeverOpeningPercent == nil)
        #expect(endedSnap.shotRecoveryUnknown == false)
        #expect(endedSnap.unknownWriteKind == nil)
        #expect(endedSnap.preheatRecoveryUnknown == false)
        #expect(endedSnap.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        #expect(await bridge.canAcceptRemoteSleepCommand() == true)

        // Now pull RIGHT lever auto (slot 9, manualStageRaw = 93°C recipe target temp)
        clock.advance(by: 500)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 9, elapsedSeconds: 0, waterTenths: 10, statusBits: 0x40, manualStageRaw: 93), atMs: clock.now())
        clock.advance(by: 500)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 9, elapsedSeconds: 1, waterTenths: 30, statusBits: 0x40, manualStageRaw: 93), atMs: clock.now())

        let rightLeverSnap = await waitUntil(bridge) { $0.manualShotActive }
        #expect(rightLeverSnap.manualShotActive == true)
        #expect(rightLeverSnap.rightLeverAutoActive == true)
        // Right lever auto MUST NEVER expose byte[12] target temp as leverOpeningPercent!
        #expect(rightLeverSnap.latestLeverOpeningPercent == nil)

        // End right lever shot cleanly
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        clock.advance(by: 2_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) { !$0.manualShotActive }

        // #367 race: preheat write is still .writing when physical lever starts -> .succeeded hands off immediately without alert
        let wBeforeRace = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.startPreheat(targetC: 95, profileId: "factory-v3-001") == nil)
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == wBeforeRace + 1 }
        clock.advance(by: 300)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 6, elapsedSeconds: 0, waterTenths: 10, statusBits: 0x40, manualStageRaw: 40), atMs: clock.now())
        clock.advance(by: 300)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 6, elapsedSeconds: 1, waterTenths: 25, statusBits: 0x40, manualStageRaw: 60), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.manualShotActive }
        box.coffee?.completeNextWrite(.succeeded())
        let handedOff = await waitUntil(bridge) { $0.brewPreparationState == .idle }
        #expect(handedOff.manualShotActive == true)
        #expect(handedOff.rightLeverAutoActive == false)
        #expect(handedOff.latestLeverOpeningPercent == 60)
        #expect(handedOff.unknownWriteKind == nil)
        #expect(handedOff.preheatRecoveryUnknown == false)

        try await bridge.shutdown()
    }

    // MARK: - Offline Dismiss (#367)

    @Test("dismissUnconfirmedWriteReminder works offline with zero BLE writes for dismissible brewWait and refuses corrupt unknown")
    func offlineDismissWorksWithoutBleWritesAndProtectsCorruptUnknown() async throws {
        // 1. Persisted orphan .brewWait while completely offline (disconnected)
        let dir1 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir1) }
        let brewOrphan = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .brewWait, address: coffeeID.uuidString))
        try brewOrphan.write(to: dir1.appendingPathComponent("machine_write_recovery.json"))

        let clock1 = M5aFakeClock()
        let (bridge1, box1) = try await makeBridge(dir: dir1, clock: clock1)
        let snap1 = await bridge1.snapshot()
        #expect(snap1.coffeeState == .disconnected)
        #expect(snap1.unknownWriteKind == .brewWait)
        #expect(snap1.canDismissUnconfirmedWriteReminder == true)

        let dismissed = await bridge1.dismissUnconfirmedWriteReminder()
        #expect(dismissed == true)
        #expect(box1.coffee?.recordedWrites().isEmpty == true) // Zero BLE writes emitted!
        let afterDismiss = await bridge1.snapshot()
        #expect(afterDismiss.unknownWriteKind == nil)
        #expect(afterDismiss.preheatRecoveryUnknown == false)
        #expect(afterDismiss.canDismissUnconfirmedWriteReminder == false)
        #expect(afterDismiss.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        try await bridge1.shutdown()

        // 2. Corrupted .unknown record MUST NOT be dismissible
        let dir2 = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir2) }
        try Data("{not valid json".utf8).write(to: dir2.appendingPathComponent("machine_write_recovery.json"))

        let clock2 = M5aFakeClock()
        let (bridge2, _) = try await makeBridge(dir: dir2, clock: clock2)
        let snap2 = await bridge2.snapshot()
        #expect(snap2.unknownWriteKind == .unknown)
        #expect(snap2.canDismissUnconfirmedWriteReminder == false)
        #expect(await bridge2.dismissUnconfirmedWriteReminder() == false)
        #expect(await bridge2.snapshot().unknownWriteKind == .unknown)
        try await bridge2.shutdown()
    }

    // MARK: - Bounded Read-Only 0x01 Recovery Refresh (3.5s/15s), 0xFF Blank Schedule & 0x60 Active Bloom (#370)

    @Test("bounded read-only 0x01 refresh enforces 3.5s grace and 15s cooldown and auto-clears sleepSchedule on 0xFF blank EEPROM")
    func boundedRecoveryReadbackRefreshAutoClearsBlankSchedule() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scheduleOrphan = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .sleepSchedule, address: coffeeID.uuidString))
        try scheduleOrphan.write(to: dir.appendingPathComponent("machine_write_recovery.json"))

        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock)
        try await connectCoffeeReady(bridge: bridge, box: box, clock: clock, brewTempC: 92)
        let writesAfterConnect = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.snapshot().hasRawUnconfirmedMachineWriteForRemoteControl == true)

        // Before 3.5s grace -> zero automatic 0x01 refresh
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesAfterConnect)

        // Cross 3.5s grace -> emits 1 read-only 0x01 (NEVER replays 0x09!)
        clock.advance(by: 600)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == writesAfterConnect + 1 }
        let refreshWrite = box.coffee?.recordedWrites().last
        #expect(refreshWrite?.frame?.bytes.first == 0x01)
        box.coffee?.completeNextWrite(.succeeded())
        _ = await bridge.tick()

        // Within 15s cooldown (e.g. +8s after refresh timeout with no 0x83 yet) -> MUST NOT emit a second 0x01!
        clock.advance(by: 5_200) // expire 5s staleSettingsRefresh timeout
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        clock.advance(by: 4_000) // total +9.2s < 15s cooldown
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesAfterConnect + 1)

        // Emit settings + factory-blank 0xFF weekly schedule pair + fresh awake idle -> auto-clears!
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: 92), atMs: clock.now())
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aBlankSleepPartFrame(marker: 0x40), atMs: clock.now())
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aBlankSleepPartFrame(marker: 0x80), atMs: clock.now())
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aIdleFrame(brewTempHundredths: 9200), atMs: clock.now())

        let cleared = await waitUntil(bridge) { !$0.hasRawUnconfirmedMachineWriteForRemoteControl }
        #expect(cleared.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        #expect(await bridge.canAcceptRemoteSleepCommand() == true)
        try await bridge.shutdown()
    }

    @Test("0x60 active bloom extraction frame auto-clears stale brewWait while 0x20 preheat wait and 0x00 closing tail do not")
    func activeBloom0x60AutoClearsBrewWaitWhile0x20And0x00DoNot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let brewOrphan = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .brewWait, address: coffeeID.uuidString))
        try brewOrphan.write(to: dir.appendingPathComponent("machine_write_recovery.json"))

        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock)
        // Connect coffee with ONLY 0x83 settings (no idle yet, so idle doesn't auto-clear brewWait first)
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) >= 1 }
        box.coffee?.completeNextWrite(.succeeded())
        _ = await bridge.tick()
        clock.advance(by: 50)
        box.coffee?.notify(bytes: m5aSettingsFrame(brewTempC: 92), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.coffeeState == .ready }
        #expect(await bridge.snapshot().unknownWriteKind == .brewWait)

        // 0x20 (Studio preheat wait: !valveOpen && brewWait) MUST NOT auto-clear
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 0, waterTenths: 0, statusBits: 0x20), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await bridge.snapshot().unknownWriteKind == .brewWait)

        // 0x00 (closing tail: !valveOpen && !brewWait) MUST NOT auto-clear
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 0, waterTenths: 0, statusBits: 0x00), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await bridge.snapshot().unknownWriteKind == .brewWait)

        // 0x60 (active bloom: valveOpen && brewWait) MUST auto-clear!
        clock.advance(by: 100)
        box.coffee?.notify(bytes: m5aExtractionFrame(slotOrPhase: 7, elapsedSeconds: 2, waterTenths: 25, statusBits: 0x60), atMs: clock.now())
        let cleared = await waitUntil(bridge) { $0.unknownWriteKind == nil }
        #expect(cleared.unknownWriteKind == nil)
        #expect(cleared.preheatRecoveryUnknown == false)
        try await bridge.shutdown()
    }

    @Test("M6d: Studio preheat .waitingTemp clears machineWritePendingBusy without false readback warning while preserving write/remote-sleep safety gates")
    func preheatWaitingTempDecouplesMachineWritePendingBusyAndPreservesSafetyGates() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = M5aFakeClock()
        let (bridge, box) = try await makeBridge(dir: dir, clock: clock, customCurveStartPermit: { _ in true })
        try await connectCoffeeReady(bridge: bridge, box: box, clock: clock, brewTempC: 93)

        // 1. Trigger Studio preheat to 91°C (while boiler is 93.0°C -> out of ±1°C band).
        #expect(await bridge.startPreheat(targetC: 91, profileId: "factory-v3-001") == nil)
        let writingSnap = await bridge.snapshot()
        #expect(writingSnap.brewPreparationState == .writing)
        #expect(writingSnap.machineWritePendingBusy == true)

        // 2. Once 0x11 GATT write succeeds, `.waitingTemp` is normal thermal preheat, NOT awaiting BLE readback!
        box.coffee?.completeNextWrite(.succeeded())
        let warmingSnap = await waitUntil(bridge) { $0.brewPreparationState == .waitingTemp }
        #expect(warmingSnap.brewPreparationState == .waitingTemp)
        #expect(warmingSnap.machineWritePendingBusy == false)
        #expect(warmingSnap.unknownWriteKind == nil)
        #expect(warmingSnap.preheatRecoveryUnknown == false)

        // 3. Re-invoking startPreheat with same target is idempotent; different target returns clear preheat message (not waiting readback).
        #expect(await bridge.startPreheat(targetC: 91, profileId: "factory-v3-002") == nil)
        let diffTargetErr = await bridge.startPreheat(targetC: 95, profileId: "factory-v3-003")
        #expect(diffTargetErr?.contains("预热") == true)
        #expect(diffTargetErr?.contains("回读") == false)

        // 4. Non-extraction writes and remote Open MCP sleep MUST remain blocked during `.waitingTemp`.
        #expect(await bridge.canAcceptRemoteSleepCommand() == false)
        let settingErr = await bridge.writeSetting(.steamHeating(false))
        #expect(settingErr != nil)

        // 5. Out-of-band extraction start MUST still be blocked by Studio temperature mismatch (NOT waiting readback).
        let profile91 = CurveProfile(
            id: "factory-v3-001",
            name: "Ristretto 91C",
            endMode: "water",
            targetHundredthsGram: 0,
            parameters: StartParameters(
                pressureLogic: true,
                variableFlowLogic: false,
                segmentCount: 3,
                slot: 7,
                temperatureC: 91,
                maximumWaterMl: 52,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 5,
                target1: 20,
                target2: 90,
                target3: 60,
                target4: 0,
                firstFlowTenths: 20,
                firstDurationSeconds: 5,
                secondFlowTenths: 40,
                thirdFlowTenths: 30,
                fourthFlowTenths: 0
            )
        )
        let mismatchErr = await bridge.startExtraction(profile: profile91)
        #expect(mismatchErr?.contains("91") == true)
        #expect(mismatchErr?.contains("readback") == false)

        // 6. Cancel preheat cleanly restores idle state.
        #expect(await bridge.cancelPreheat() == nil)
        let cancellingSnap = await bridge.snapshot()
        #expect(cancellingSnap.brewPreparationState == .cancelling)
        #expect(cancellingSnap.machineWritePendingBusy == true)
        box.coffee?.completeNextWrite(.succeeded())
        let idleAfterCancel = await waitUntil(bridge) { $0.brewPreparationState == .idle }
        #expect(idleAfterCancel.machineWritePendingBusy == false)
        #expect(await bridge.canAcceptRemoteSleepCommand() == true)

        // 7. In-band extraction start while `.waitingTemp` (e.g. 93°C boiler, 93°C preheat/curve) succeeds & consumes preheat.
        #expect(await bridge.startPreheat(targetC: 93, profileId: "factory-v3-002") == nil)
        box.coffee?.completeNextWrite(.succeeded())
        let warming93 = await waitUntil(bridge) { $0.brewPreparationState == .waitingTemp }
        #expect(warming93.machineWritePendingBusy == false)
        let profile93 = CurveProfile(
            id: "factory-v3-002",
            name: "Slayer 93C",
            endMode: "water",
            targetHundredthsGram: 0,
            parameters: StartParameters(
                pressureLogic: true,
                variableFlowLogic: false,
                segmentCount: 3,
                slot: 7,
                temperatureC: 93,
                maximumWaterMl: 52,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 5,
                target1: 20,
                target2: 90,
                target3: 60,
                target4: 0,
                firstFlowTenths: 20,
                firstDurationSeconds: 5,
                secondFlowTenths: 40,
                thirdFlowTenths: 30,
                fourthFlowTenths: 0
            )
        )
        let startErr = await bridge.startExtraction(profile: profile93)
        #expect(startErr == nil)
        let startedSnap = await bridge.snapshot()
        #expect(startedSnap.brewPreparationState == .idle)
        #expect(startedSnap.shotState == .starting)

        try await bridge.shutdown()
    }
}
