import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class BridgeFakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var nowValue: Int64 = 10_000

    func now() -> Int64 { lock.withLock { nowValue } }
    func advance(by delta: Int64) { lock.withLock { nowValue += delta } }
}

private final class BridgeFakePeripheral: BLEPeripheralBackend, @unchecked Sendable {
    let identifier: UUID
    private let lock = NSLock()
    var writes: [(data: Data, service: String, characteristic: String, writeType: GattWriteType)] = []
    var notifies: [(enabled: Bool, service: String, characteristic: String)] = []

    init(identifier: UUID) {
        self.identifier = identifier
    }

    var canSendWriteWithoutResponse: Bool { true }
    func maximumWriteValueLength(for writeType: GattWriteType) -> Int { 185 }
    func discoverServices(_ serviceUUIDs: [String]?) {}
    func discoverCharacteristics(_ characteristicUUIDs: [String]?, for serviceUUID: String) {}
    func setNotifyValue(_ enabled: Bool, serviceUUID: String, characteristicUUID: String) {
        lock.withLock { notifies.append((enabled, serviceUUID, characteristicUUID)) }
    }
    func writeValue(_ data: Data, serviceUUID: String, characteristicUUID: String, writeType: GattWriteType) {
        lock.withLock { writes.append((data, serviceUUID, characteristicUUID, writeType)) }
    }
    func snapshotWrites() -> [(data: Data, service: String, characteristic: String, writeType: GattWriteType)] {
        lock.withLock { writes }
    }
}

private final class BridgeFakeCentralBackend: BLECentralBackend, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _delegate: (any BLECentralBackendDelegate)?
    private var peripherals: [UUID: BridgeFakePeripheral] = [:]
    var connectCalls: [UUID] = []
    var disconnectCalls: [UUID] = []

    var state: BLEAdapterState { .poweredOn }
    var delegate: (any BLECentralBackendDelegate)? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    func register(_ peripheral: BridgeFakePeripheral) {
        lock.withLock { peripherals[peripheral.identifier] = peripheral }
    }
    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] {
        lock.withLock { identifiers.compactMap { peripherals[$0] } }
    }
    func startScan(serviceUUIDs: [String]?) {}
    func stopScan() {}
    func connect(_ peripheral: any BLEPeripheralBackend) {
        lock.withLock { connectCalls.append(peripheral.identifier) }
    }
    func disconnect(peripheralID: UUID) throws {
        lock.withLock { disconnectCalls.append(peripheralID) }
    }
    func cancelPeripheralConnection(_ peripheral: any BLEPeripheralBackend) {
        lock.withLock { disconnectCalls.append(peripheral.identifier) }
    }
    func emitConnect(_ id: UUID) { delegate?.centralBackend(self, didConnect: id) }
    func emitDisconnect(_ id: UUID, reason: String = "dropped") {
        delegate?.centralBackend(self, didDisconnect: id, reason: reason)
    }
}

/// Scriptable mock `GattTransportDriver` allowing deterministic control of connect/discover/subscribe/write/notifications.
private final class BridgeScriptedDriver: GattTransportDriver, @unchecked Sendable {
    struct RecordedOp: Sendable {
        let generation: UInt64
        let token: UInt64
        let kind: String
        let frame: ByteFrame?
    }

    private let lock = NSLock()
    let events: CoreBluetoothGattEvents
    var ops: [RecordedOp] = []
    var closedGenerations: [UInt64] = []
    var autoAckNonWrite = true
    var autoAckWrite = false
    var writeResultOverride: GattOperationResult?
    var failConnect = false
    var failClose = false
    var discoverServices: [GattCharacteristicInfo]

    init(
        role: DeviceRole,
        events: CoreBluetoothGattEvents
    ) {
        self.events = events
        if role == .coffee {
            self.discoverServices = [
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeNotify, write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: KnownGatt.coffeeWrite, write: true, writeWithoutResponse: false, notify: false, indicate: false),
            ]
        } else {
            let binding = BookooScaleProtocolAdapter.binding!
            self.discoverServices = [
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.notifyUUID), write: false, writeWithoutResponse: false, notify: true, indicate: false),
                GattCharacteristicInfo(endpoint: GattEndpoint(serviceUUID: binding.serviceUUID, characteristicUUID: binding.writeUUID!), write: true, writeWithoutResponse: true, notify: false, indicate: false),
            ]
        }
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "connect", frame: nil)) }
        if failConnect { return .rejected(reason: "scripted connect failure") }
        if autoAckNonWrite { events.onComplete(generation, token, .succeeded()) }
        return .accepted
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "discover", frame: nil)) }
        if autoAckNonWrite { events.onComplete(generation, token, .succeeded(characteristics: discoverServices)) }
        return .accepted
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "mtu", frame: nil)) }
        if autoAckNonWrite { events.onComplete(generation, token, .succeeded()) }
        return .accepted
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: token, kind: "subscribe", frame: nil)) }
        if autoAckNonWrite { events.onComplete(generation, token, .succeeded()) }
        return .accepted
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        let override: GattOperationResult?
        let autoAck: Bool
        lock.lock()
        ops.append(RecordedOp(generation: generation, token: token, kind: "write", frame: frame))
        override = writeResultOverride
        autoAck = autoAckWrite
        lock.unlock()
        if let override {
            events.onComplete(generation, token, override)
        } else if autoAck {
            events.onComplete(generation, token, .succeeded())
        }
        return .accepted
    }

    func disconnect(generation: UInt64) {
        lock.withLock { ops.append(RecordedOp(generation: generation, token: 0, kind: "disconnect", frame: nil)) }
    }

    func close(generation: UInt64) throws {
        let shouldFail = lock.withLock { () -> Bool in
            closedGenerations.append(generation)
            return failClose
        }
        if shouldFail {
            throw SessionError.invalidArgument("simulated driver close failure")
        }
    }

    func completeLastWrite(_ result: GattOperationResult) {
        let last = lock.withLock { ops.last(where: { $0.kind == "write" }) }
        guard let last else { return }
        events.onComplete(last.generation, last.token, result)
    }

    func notify(bytes: [UInt8], endpoint: GattEndpoint = KnownGatt.coffeeNotify, atMs: Int64) {
        let gen = lock.withLock { ops.last(where: { $0.kind == "connect" })?.generation ?? 1 }
        events.onNotification(gen, endpoint, bytes, atMs)
    }

    func recordedWrites() -> [RecordedOp] {
        lock.withLock { ops.filter { $0.kind == "write" } }
    }

    func connectGenerations() -> [UInt64] {
        lock.withLock { ops.filter { $0.kind == "connect" }.map(\.generation) }
    }

    func closedCount() -> Int {
        lock.withLock { closedGenerations.count }
    }
}

private final class DriverBox: @unchecked Sendable {
    private let lock = NSLock()
    var coffee: BridgeScriptedDriver?
    var scales: [BridgeScriptedDriver] = []
    var latestScale: BridgeScriptedDriver? { lock.withLock { scales.last } }
    func setCoffee(_ d: BridgeScriptedDriver) { lock.withLock { coffee = d } }
    func appendScale(_ d: BridgeScriptedDriver) { lock.withLock { scales.append(d) } }
}

private func withXor(_ body: [UInt8]) -> [UInt8] {
    var out = body
    out.append(ByteFrame.xorChecksum(body))
    return out
}

private func sampleSettingsFrame(
    flags: UInt8 = 0x3E, // studio=1, brewHeat=1, steamHeat=1, light=1, piped=1
    brewTempC: UInt8 = 92,
    cupCount: UInt16 = 25
) -> [UInt8] {
    withXor([
        0x83, 1, 0x13, flags, // fw 1.1.3
        brewTempC, 0, 124, 60, 25,
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF),
        0,
    ])
}

private func sampleIdleFrame(
    brewTempHundredths: UInt16 = 9200,
    sleepStateRaw: UInt8 = 0,
    alarmBits: UInt16 = 0,
    cupCount: UInt16 = 25
) -> [UInt8] {
    withXor([
        0x40, 0x00,
        UInt8((brewTempHundredths >> 8) & 0xFF), UInt8(brewTempHundredths & 0xFF),
        UInt8((12400 >> 8) & 0xFF), UInt8(12400 & 0xFF),
        0, 10,
        sleepStateRaw, 0, 0, 0,
        UInt8((alarmBits >> 8) & 0xFF), UInt8(alarmBits & 0xFF),
        UInt8((cupCount >> 8) & 0xFF), UInt8(cupCount & 0xFF),
        0x03, 0x4B,
    ])
}

private actor AsyncSignal {
    private var signalled = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func signal() {
        guard !signalled else { return }
        signalled = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }

    func wait() async {
        if signalled { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

@Suite("LiveRuntimeBridge Round 2 Regression Tests")
struct LiveRuntimeBridgeTests {
    private let coffeeID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let scaleID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("hoyi-bridge-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func waitUntil(
        maxTicks: Int = 40,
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
        maxTicks: Int = 60,
        _ bridge: LiveRuntimeBridge,
        predicate: @escaping @HoyiSessionActor (LiveRuntimeBridge) -> Bool
    ) async -> Bool {
        _ = await bridge.tick()
        if await predicate(bridge) { return true }
        for _ in 0..<maxTicks {
            try? await Task.sleep(for: .milliseconds(5))
            _ = await bridge.tick()
            if await predicate(bridge) { return true }
        }
        return false
    }

    private func makeBridge(
        dir: URL,
        clock: BridgeFakeClock,
        coordinator: CentralManagerCoordinator? = nil,
        backend: BridgeFakeCentralBackend = BridgeFakeCentralBackend(),
        driverBox: DriverBox = DriverBox(),
        traceStore: TraceStore? = nil,
        allowedStartFrames: Set<String> = [],
        customPressureStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false },
        customCurveStartPermit: @escaping @Sendable (StartParameters) -> Bool = { _ in false }
    ) async throws -> (LiveRuntimeBridge, CentralManagerCoordinator, DriverBox) {
        let coord = coordinator ?? CentralManagerCoordinator(backend: backend)
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: dir,
            traceStore: traceStore,
            allowedStartFrames: allowedStartFrames,
            backend: backend,
            coordinator: coord,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = BridgeScriptedDriver(role: .coffee, events: events)
                driverBox.setCoffee(d)
                return d
            },
            scaleDriverFactory: { _, events in
                let d = BridgeScriptedDriver(role: .scale, events: events)
                driverBox.appendScale(d)
                return d
            },
            customPressureStartPermit: customPressureStartPermit,
            customCurveStartPermit: customCurveStartPermit
        )
        return (bridge, coord, driverBox)
    }

    private func authenticateCoffeeReady(
        bridge: LiveRuntimeBridge,
        driverBox: DriverBox,
        clock: BridgeFakeClock,
        brewTempC: UInt8 = 92,
        flags: UInt8 = 0x3E,
        cupCount: UInt16 = 25
    ) async throws {
        let writesBefore = driverBox.coffee?.recordedWrites().count ?? 0
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        _ = await waitUntil(bridge) { _ in
            (driverBox.coffee?.recordedWrites().count ?? 0) > writesBefore
        }
        driverBox.coffee?.completeLastWrite(.succeeded())
        _ = await bridge.tick()
        driverBox.coffee?.notify(bytes: sampleSettingsFrame(flags: flags, brewTempC: brewTempC, cupCount: cupCount), atMs: clock.now())
        driverBox.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: UInt16(brewTempC) * 100, cupCount: cupCount), atMs: clock.now())
        let snap = await waitUntil(bridge) { $0.coffeeState == .ready && $0.settings != nil }
        #expect(snap.coffeeState == .ready)
    }

    // 1. `.live -> .mock -> .live` coordinator lifecycle without `coordinatorClosed`
    @Test
    func liveMockLiveCycleReusesCoordinatorWithoutClosedError() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let backend = BridgeFakeCentralBackend()
        let (bridge1, coordinator, box1) = try await makeBridge(dir: dir, clock: clock, backend: backend)

        try await authenticateCoffeeReady(bridge: bridge1, driverBox: box1, clock: clock)
        try await bridge1.shutdown()

        // Coordinator MUST still accept .mock then .live without throwing coordinatorClosed.
        try await coordinator.setRuntimeMode(.mock)
        #expect(await coordinator.runtimeMode == .mock)
        try await coordinator.setRuntimeMode(.live)
        #expect(await coordinator.runtimeMode == .live)

        let box2 = DriverBox()
        let (bridge2, _, _) = try await makeBridge(dir: dir, clock: clock, coordinator: coordinator, backend: backend, driverBox: box2)
        try await authenticateCoffeeReady(bridge: bridge2, driverBox: box2, clock: clock)
        try await bridge2.shutdown()
    }

    // 2. Normal write/preheat never triggers UNKNOWN; in-flight dismiss refused; watchdog transitions lost readback to UNKNOWN
    @Test
    func normalWriteStaysNonUnknownRefusesPrematureClearAndWatchdogExpiresToUnknown() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        // Start a normal brew temperature write; ACK transport, withhold 0x83 readback.
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)
        box.coffee?.completeLastWrite(.succeeded())
        let inFlight = await bridge.tick()
        #expect(inFlight.unknownWriteKind == nil)
        #expect(inFlight.preheatRecoveryUnknown == false)
        #expect(inFlight.shotRecoveryUnknown == false)

        // Trying to manually acknowledge an active in-flight write MUST be refused so the tracker isn't wedged.
        #expect(await bridge.acknowledgeUnknownOutcome() != nil)

        // Advance clock past 6_000ms MachineWriteWatchdog deadline -> tracker transitions to .unknown.
        // Under #371, idle .setting stays quiet in UI `unknownWriteKind`, while raw conservative remote
        // control still observes `hasRawUnconfirmedMachineWriteForRemoteControl == true`.
        clock.advance(by: 6_500)
        let expired = await bridge.tick()
        #expect(expired.unknownWriteKind == nil)
        #expect(expired.hasRawUnconfirmedMachineWriteForRemoteControl == true)
        #expect(await bridge.settingsTrackerStateForTesting == .unknown)

        // Explicit manual acknowledgement now succeeds AND clears the raw unconfirmed write.
        #expect(await bridge.acknowledgeUnknownOutcome() == nil)
        let cleared = await bridge.tick()
        #expect(cleared.unknownWriteKind == nil)
        #expect(cleared.hasRawUnconfirmedMachineWriteForRemoteControl == false)

        #expect(await bridge.writeSetting(.brewTemperature(celsius: 95)) == nil)
        box.coffee?.completeLastWrite(.succeeded())
        driverBoxNotify(box, bytes: sampleSettingsFrame(brewTempC: 95), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 95 }
        #expect(confirmed.unknownWriteKind == nil)
        try await bridge.shutdown()
    }

    private func connectScaleReady(
        bridge: LiveRuntimeBridge,
        driverBox: DriverBox,
        clock: BridgeFakeClock
    ) async throws -> BridgeScriptedDriver {
        try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
        let driver = try #require(driverBox.latestScale)
        driver.autoAckWrite = true
        // Wait for async connect/discover/mtu/subscribe hops without burning stageDeadline.
        var snap = await waitUntil(maxTicks: 40, bridge) { $0.scaleState == .initializing || $0.scaleState == .synchronizing || $0.scaleState == .ready || $0.scaleState == .failed }
        // Advance clock cleanly through Bookoo's 3 timed init commands (500ms, 1000ms, 2000ms).
        for (idx, delay) in [Int64(550), 1_050, 2_050].enumerated() where snap.scaleState == .initializing {
            let expectedWrites = idx + 1
            clock.advance(by: delay)
            snap = await waitUntil(maxTicks: 40, bridge) { state in
                state.scaleState != .initializing || driver.recordedWrites().count >= expectedWrites
            }
            // Let async onComplete settle so initBusy clears before next delay step.
            try? await Task.sleep(for: .milliseconds(10))
            snap = await bridge.tick()
        }
        // Emit a valid Bookoo weight frame so .synchronizing advances to .ready.
        let scaleBinding = BookooScaleProtocolAdapter.binding!
        let notifyEndpoint = GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID)
        if snap.scaleState == .synchronizing {
            driver.notify(bytes: bookooWeightFrame(grams: 12.0), endpoint: notifyEndpoint, atMs: clock.now())
            snap = await waitUntil(maxTicks: 40, bridge) { $0.scaleState == .ready || $0.scaleState == .failed }
        }
        driver.autoAckWrite = false
        #expect(snap.scaleState == .ready, "Expected scale .ready, got \(snap.scaleState) with \(driver.recordedWrites().count) init writes")
        return driver
    }
    @Test
    func preheatReadyClearsRecoveryAndRestoredOrphanReportsUnknown() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        #expect(await bridge.startPreheat(targetC: 94, profileId: "factory-v3-001") == nil)
        box.coffee?.completeLastWrite(.succeeded())
        let warming = await waitUntil(bridge) { $0.brewPreparationState == .waitingTemp }
        #expect(warming.unknownWriteKind == nil)
        #expect(warming.preheatRecoveryUnknown == false)
        #expect(warming.brewPreparationState == .waitingTemp)

        // Fresh idle frame reaches 94.00°C -> .ready clears durable machineWriteRecovery.
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
        let readySnap = await waitUntil(bridge) { $0.brewPreparationState == .ready }
        #expect(readySnap.preheatRecoveryUnknown == false)
        #expect(readySnap.unknownWriteKind == nil)

        // Cancel preheat failure clears recovery & surfaces error message.
        #expect(await bridge.cancelPreheat() == nil)
        box.coffee?.completeLastWrite(.failed(reason: "cancel failed"))
        let cancelFailed = await waitUntil(bridge) { $0.brewPreparationState == .idle || $0.lastMessage != nil }
        #expect(cancelFailed.preheatRecoveryUnknown == false)
        #expect(cancelFailed.lastMessage != nil)
        try await bridge.shutdown()

        // Persisted orphan recovery restored on cold startup MUST report genuine UNKNOWN.
        let orphanDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: orphanDir) }
        let shotJSON = try JSONEncoder().encode(ShotRecoveryState.Record(pending: true, address: coffeeID.uuidString))
        try shotJSON.write(to: orphanDir.appendingPathComponent("shot_recovery.json"))
        let writeJSON = try JSONEncoder().encode(MachineWriteRecoveryState.Record(kind: .setting, address: coffeeID.uuidString))
        try writeJSON.write(to: orphanDir.appendingPathComponent("machine_write_recovery.json"))

        let (orphanBridge, _, orphanBox) = try await makeBridge(dir: orphanDir, clock: clock)
        let orphanSnap = await orphanBridge.snapshot()
        #expect(orphanSnap.shotRecoveryUnknown == true)
        // #371 silences idle .setting from UI unknownWriteKind while preserving raw conservative state.
        #expect(orphanSnap.unknownWriteKind == nil)
        #expect(orphanSnap.hasRawUnconfirmedMachineWriteForRemoteControl == true)

        try await authenticateCoffeeReady(bridge: orphanBridge, driverBox: orphanBox, clock: clock)
        #expect(await orphanBridge.acknowledgeUnknownOutcome() == nil)
        let afterClear = await orphanBridge.snapshot()
        #expect(afterClear.shotRecoveryUnknown == false)
        #expect(afterClear.unknownWriteKind == nil)
        #expect(afterClear.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        try await orphanBridge.shutdown()
    }

    // 4. downlinkRecovery.tick() executes read-only 0x01 probe when malformed packet arrives while idle
    @Test
    func downlinkRecoveryTickExecutesReadOnlyProbe() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        // Feed a malformed truncated coffee frame -> arms sentinel read-only 0x01 probe.
        box.coffee?.notify(bytes: [0x40, 0x01], atMs: clock.now())
        _ = await waitUntil(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) > writesBefore
        }
        let writesAfter = box.coffee?.recordedWrites() ?? []
        #expect(writesAfter.count == writesBefore + 1)
        // First byte of read-only probe is auth opcode 0x01.
        #expect(writesAfter.last?.frame?.bytes.first == 0x01)
        try await bridge.shutdown()
    }

    // 5. connectScale rejected by extraction lock preserves existing scale driver; concurrent connectCoffee rejected cleanly
    @Test
    func connectScaleRejectionPreservesExistingConnectionAndConcurrentConnectBlocked() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, coordinator, box) = try await makeBridge(dir: dir, clock: clock)

        let initialScaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
        let scalesBeforeReject = box.scales.count

        // Simulate active extraction lock on coordinator.
        await coordinator.updateExtractionState(.running, coffeeAddress: coffeeID.uuidString)
        await #expect(throws: (any Error).self) {
            try await bridge.connectScale(address: UUID().uuidString, protocolId: BookooScaleProtocolAdapter.id)
        }
        // Existing scale driver MUST remain open and intact (zero premature teardown!).
        #expect(initialScaleDriver.closedCount() == 0)
        #expect(box.scales.count == scalesBeforeReject)

        await coordinator.updateExtractionState(.idle, coffeeAddress: nil)

        // Race two concurrent connectCoffee attempts and ensure driver connect generations never collide.
        let addr1 = coffeeID.uuidString
        let addr2 = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!.uuidString
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                (try? await bridge.connectCoffee(address: addr1, password: "123456")) != nil
            }
            group.addTask {
                (try? await bridge.connectCoffee(address: addr2, password: "123456")) != nil
            }
            for await _ in group {}
        }
        let connectGens = box.coffee?.connectGenerations() ?? []
        #expect(Set(connectGens).count == connectGens.count)

        try await bridge.shutdown()
    }

    // 6. arm(...) failure rolls back tracker via MachineWriteRegistration.begin so subsequent writes aren't wedged
    @Test
    func armFailureRollsBackTrackerAndAllowsSubsequentWrite() async throws {
        let dir = try makeTempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        // Place a directory where machine_write_recovery.json must be written so atomic write fails deterministically
        // even under root privileges.
        let writeRecordURL = dir.appendingPathComponent("machine_write_recovery.json")
        try? FileManager.default.removeItem(at: writeRecordURL)
        try FileManager.default.createDirectory(at: writeRecordURL, withIntermediateDirectories: true)

        let armErr = await bridge.writeSetting(.brewTemperature(celsius: 93))
        #expect(armErr != nil)
        let afterFail = await bridge.snapshot()
        #expect(afterFail.unknownWriteKind == nil)

        // Restore path -> tracker MUST NOT be stuck in .writing; next write succeeds cleanly.
        try FileManager.default.removeItem(at: writeRecordURL)
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)
        box.coffee?.completeLastWrite(.succeeded())
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 94), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 94 }
        #expect(confirmed.unknownWriteKind == nil)
        try await bridge.shutdown()
    }

    // 7. Preflight tare timeout returning controller to .idle clears shotRecovery (no phantom UNKNOWN)
    @Test
    func preflightAbortClearsShotRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            allowedStartFrames: [startHex]
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
        let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)

        // Deliver fresh coffee idle frame + fresh non-zero Bookoo weight packet right before startExtraction.
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        let scaleBinding = BookooScaleProtocolAdapter.binding!
        scaleDriver.notify(bytes: bookooWeightFrame(grams: 12.0), endpoint: GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.scaleObservation != nil && $0.coffeeAtMs != nil }

        let profile = CurveProfile(
            id: "test-weight",
            name: "Test Weight",
            endMode: "WEIGHT",
            targetHundredthsGram: 3600,
            parameters: params,
            compensationHundredthsGram: 0,
            scaleMode: true
        )
        let tareWritesBefore = scaleDriver.recordedWrites().count
        #expect(await bridge.startExtraction(profile: profile) == nil)
        // Wait for preflight tare write, ACK it, then withhold near-zero confirmation past 5s deadline.
        _ = await waitUntil(bridge) { _ in scaleDriver.recordedWrites().count > tareWritesBefore }
        scaleDriver.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.shotState == .starting }
        clock.advance(by: 5_500)
        // Keep coffee idle frame fresh so abort reports .idle cleanly.
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        let aborted = await waitUntil(bridge) { $0.shotState == .idle }
        #expect(aborted.shotState == .idle)
        #expect(aborted.shotRecoveryUnknown == false)
        try await bridge.shutdown()
    }

    // 8. Flow-only shot 0x02 handoff forwards onStartCommandSent -> 7s without 0x80 flags startUnresponsive
    @Test
    func startCommandSentTriggersStartUnresponsiveAfter7s() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            allowedStartFrames: [startHex]
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let profile = CurveProfile(
            id: "test-flow",
            name: "Test Flow",
            endMode: "VOLUME",
            targetHundredthsGram: 0,
            parameters: params,
            compensationHundredthsGram: 0,
            scaleMode: false
        )
        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.startExtraction(profile: profile) == nil)
        _ = await waitUntil(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) > writesBefore
        }
        box.coffee?.completeLastWrite(.succeeded())
        let running = await waitUntil(bridge) { $0.shotState == .running }
        #expect(running.shotState == .running)
        #expect(running.startUnresponsive == false)

        // Advance past 7s start telemetry timeout without emitting any 0x80 frame.
        clock.advance(by: 7_500)
        let unresponsive = await bridge.tick()
        #expect(unresponsive.startUnresponsive == true)
        try await bridge.shutdown()
    }

    // 9. Round 3 Critical #1(a): .unknown -> .reconciled mismatched readback MUST keep unknownWriteKind visible
    //     and acknowledgeUnknownOutcome() clears machineWriteRecovery and unlocks subsequent writes.
    @Test
    func mismatchedReadbackReconciledKeepsWarningAndAcknowledgeUnlocks() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        #expect(await bridge.writeSetting(.brewTemperature(celsius: 95)) == nil)
        box.coffee?.completeLastWrite(.succeeded())
        // Wait deterministically for async transport ACK to transition tracker to .waitingReadback & arm watchdog.
        #expect(await waitUntilCondition(bridge) { b in
            b.settingsTrackerStateForTesting == .waitingReadback
                && b.hasPendingWatchdogDeadlineForTesting
        })

        // Expire watchdog -> .unknown (quiet in UI under #371, raw unconfirmed true).
        clock.advance(by: 6_500)
        let expired = await bridge.tick()
        #expect(expired.unknownWriteKind == nil)
        #expect(expired.hasRawUnconfirmedMachineWriteForRemoteControl == true)

        // Emit mismatched 0x83 readback (92°C instead of 95°C) -> tracker moves to .reconciled,
        // while durable machineWriteRecovery.pending remains true (idle is stale).
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.settingsTrackerStateForTesting == .reconciled
        })
        let reconciled = await bridge.tick()
        #expect(reconciled.unknownWriteKind == nil)
        #expect(reconciled.hasRawUnconfirmedMachineWriteForRemoteControl == true)

        // Manual acknowledgement clears durable marker and unlocks the next write.
        #expect(await bridge.acknowledgeUnknownOutcome() == nil)
        let cleared = await bridge.tick()
        #expect(cleared.unknownWriteKind == nil)
        #expect(cleared.hasRawUnconfirmedMachineWriteForRemoteControl == false)

        // Refresh fresh idle telemetry at the advanced clock before sending the next setting write.
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.snapshot().coffeeAtMs == clock.now()
        })

        #expect(await bridge.writeSetting(.brewTemperature(celsius: 96)) == nil)
        box.coffee?.completeLastWrite(.succeeded())
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 96), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.snapshot().settings?.brewTemperatureC == 96
                && b.settingsTrackerStateForTesting == .confirmed
        })
        let confirmed = await bridge.snapshot()
        #expect(confirmed.settings?.brewTemperatureC == 96)
        #expect(confirmed.unknownWriteKind == nil)
        try await bridge.shutdown()
    }

    // 10. Round 3 Critical #1(b): Disk clear failure on preheat .ready keeps warning visible until retry succeeds.
    @Test
    func diskClearFailureOnReadyKeepsWarningUntilRetrySucceeds() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        #expect(await bridge.startPreheat(targetC: 94, profileId: "factory-v3-001") == nil)
        box.coffee?.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.brewPreparationState == .waitingTemp }

        // Block atomic overwrite of machine_write_recovery.json so clear() fails when .ready arrives.
        let writeRecordURL = dir.appendingPathComponent("machine_write_recovery.json")
        try? FileManager.default.removeItem(at: writeRecordURL)
        try FileManager.default.createDirectory(at: writeRecordURL, withIntermediateDirectories: true)

        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
        let readyWithClearFail = await waitUntil(bridge) { $0.brewPreparationState == .ready }
        #expect(readyWithClearFail.unknownWriteKind == .brewWait)

        // Acknowledge while disk is still broken -> MUST fail and keep warning visible.
        #expect(await bridge.acknowledgeUnknownOutcome() != nil)
        let stillBlocked = await bridge.snapshot()
        #expect(stillBlocked.unknownWriteKind == .brewWait)

        // Restore disk path -> retry acknowledge succeeds and clears warning.
        try FileManager.default.removeItem(at: writeRecordURL)
        #expect(await bridge.acknowledgeUnknownOutcome() == nil)
        let cleared = await bridge.snapshot()
        #expect(cleared.unknownWriteKind == nil)
        try await bridge.shutdown()
    }

    // 11a. Round 4 Important #3(a): live 0x80 extraction frame cancels in-flight probe with "machine active"
    //      and clears probing state without triggering auto-reconnect.
    @Test
    func extractionTelemetryCancelsInFlightProbe() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        box.coffee?.notify(bytes: [0x40, 0x01], atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
                && b.coffeeDownlinkProbeBusyForTesting
                && b.downlinkSnapshotForTesting.phase == .probing
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)

        // Emitting a valid 13-byte 0x80 extraction frame (no XOR trailer) while probe is in-flight
        // MUST cancel the probe immediately with "machine active" (zero auto-reconnect).
        let extFrame: [UInt8] = [
            0x80, 0x00, 0x01, // opcode, reserved, slotOrPhase
            0x00, 0x01, // elapsedSeconds = 1s
            90, // pressureTenthsBar = 9.0 bar
            0x00, 0x32, // totalWaterTenthsMl = 5.0 ml
            0x23, 0xF0, // brewTemperatureHundredthsC = 92.00C
            20, // flowTenthsMlPerSecond = 2.0 ml/s
            0x01, // statusBits
            0x00, // manualStageRaw
        ]
        if case .valid(.extraction) = HoyiCodec.decodeLive(extFrame) {
            // valid live 0x80 extraction frame
        } else {
            Issue.record("Sample 0x80 extraction frame failed HoyiCodec.decodeLive")
        }
        box.coffee?.notify(bytes: extFrame, atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.lastDownlinkProbeResultForTesting != nil
                && !b.coffeeDownlinkProbeBusyForTesting
        })

        #expect(await bridge.lastDownlinkProbeResultForTesting == .cancelled(reason: "machine active"))
        #expect(await bridge.lastDownlinkProbeOutcomeForTesting == .abortedActive)
        let dl = await bridge.downlinkSnapshotForTesting
        #expect(dl.phase == .healthy)
        #expect(dl.autoProbesUsedInCycle == 1)
        #expect(dl.autoReconnectsUsedInCycle == 0)
        let afterExt = await bridge.tick()
        #expect(afterExt.downlinkUnresponsive == false)
        #expect((box.coffee?.connectGenerations().count ?? 0) == 1)
        try await bridge.shutdown()
    }

    // 11b. Round 4 Important #3(b): non-timeout probe failure (.failed / .rejectedBeforeDispatch) on a live
    //      in-flight probe settles cleanly and skips auto-reconnect.
    @Test
    func nonTimeoutProbeFailureSkipsAutoReconnect() async throws {
        let nonTimeoutFailures: [GattOperationResult] = [
            .failed(reason: "downlink probe owner changed"),
            .rejectedBeforeDispatch(reason: "queue busy"),
        ]
        for failure in nonTimeoutFailures {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)

            let writesBefore = box.coffee?.recordedWrites().count ?? 0
            box.coffee?.notify(bytes: [0x40, 0x01], atMs: clock.now())
            #expect(await waitUntilCondition(bridge) { b in
                (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
                    && b.coffeeDownlinkProbeBusyForTesting
                    && b.downlinkSnapshotForTesting.phase == .probing
            })
            #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)

            // Complete the live in-flight probe with a non-timeout error.
            box.coffee?.completeLastWrite(failure)
            #expect(await waitUntilCondition(bridge) { b in
                b.lastDownlinkProbeResultForTesting != nil
                    && !b.coffeeDownlinkProbeBusyForTesting
            })

            #expect(await bridge.lastDownlinkProbeResultForTesting == failure)
            #expect(await bridge.lastDownlinkProbeOutcomeForTesting == .cancelledOrOther)
            let dl = await bridge.downlinkSnapshotForTesting
            #expect(dl.phase == .healthy)
            #expect(dl.isAutoReconnecting == false)
            #expect(dl.isProbing == false)
            #expect(dl.autoProbesUsedInCycle == 1)
            #expect(dl.autoReconnectsUsedInCycle == 0)
            let snap = await bridge.tick()
            #expect(snap.downlinkUnresponsive == false)
            #expect((box.coffee?.connectGenerations().count ?? 0) == 1)
            try await bridge.shutdown()
        }
    }

    // 12. Round 3/4 Important: concurrent connectCoffee and connectScale each accept one and reject one
    //     with exact .connectionRejected error; scaleSlotBlocked propagates exact error.
    @Test
    func concurrentConnectsAcceptOneRejectOneAndSurfaceExactErrors() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)

        // Concurrent connectCoffee: deterministic overlap across attachCoffeeDriver suspension.
        let c1 = UUID(uuidString: "11111111-2222-3333-4444-111111111111")!.uuidString
        let c2 = UUID(uuidString: "11111111-2222-3333-4444-222222222222")!.uuidString
        let coffeeEntered = AsyncSignal()
        let releaseCoffee = AsyncSignal()
        await bridge.setTestAfterAttachCoffeeDriver {
            await coffeeEntered.signal()
            await releaseCoffee.wait()
        }
        var coffeeOutcomes: [Result<Void, Error>] = []
        await withTaskGroup(of: Result<Void, Error>.self) { group in
            group.addTask {
                do {
                    try await bridge.connectCoffee(address: c1, password: "123456")
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                await coffeeEntered.wait()
                defer { Task { await releaseCoffee.signal() } }
                do {
                    try await bridge.connectCoffee(address: c2, password: "123456")
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            for await outcome in group { coffeeOutcomes.append(outcome) }
        }
        await bridge.setTestAfterAttachCoffeeDriver(nil)
        let coffeeSuccesses = coffeeOutcomes.filter { if case .success = $0 { return true }; return false }
        let coffeeFailures = coffeeOutcomes.compactMap { outcome -> Error? in
            if case .failure(let err) = outcome { return err }
            return nil
        }
        #expect(coffeeSuccesses.count == 1)
        #expect(coffeeFailures.count == 1)
        if let err = coffeeFailures.first as? BluetoothCoordinatorError {
            if case .connectionRejected = err {
                // expected
            } else {
                Issue.record("Expected .connectionRejected for concurrent connectCoffee, got \(err)")
            }
        } else {
            Issue.record("Expected BluetoothCoordinatorError.connectionRejected, got \(String(describing: coffeeFailures.first))")
        }

        // Concurrent connectScale: deterministic overlap across validateCanReplaceScale suspension.
        let s1 = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-111111111111")!.uuidString
        let s2 = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-222222222222")!.uuidString
        let scaleEntered = AsyncSignal()
        let releaseScale = AsyncSignal()
        await bridge.setTestAfterValidateCanReplaceScale {
            await scaleEntered.signal()
            await releaseScale.wait()
        }
        var scaleOutcomes: [Result<Void, Error>] = []
        await withTaskGroup(of: Result<Void, Error>.self) { group in
            group.addTask {
                do {
                    try await bridge.connectScale(address: s1, protocolId: BookooScaleProtocolAdapter.id)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            group.addTask {
                await scaleEntered.wait()
                defer { Task { await releaseScale.signal() } }
                do {
                    try await bridge.connectScale(address: s2, protocolId: BookooScaleProtocolAdapter.id)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }
            for await outcome in group { scaleOutcomes.append(outcome) }
        }
        await bridge.setTestAfterValidateCanReplaceScale(nil)
        let scaleSuccesses = scaleOutcomes.filter { if case .success = $0 { return true }; return false }
        let scaleFailures = scaleOutcomes.compactMap { outcome -> Error? in
            if case .failure(let err) = outcome { return err }
            return nil
        }
        #expect(scaleSuccesses.count == 1)
        #expect(scaleFailures.count == 1)
        if let err = scaleFailures.first as? BluetoothCoordinatorError {
            if case .connectionRejected = err {
                // expected
            } else {
                Issue.record("Expected .connectionRejected for concurrent connectScale, got \(err)")
            }
        } else {
            Issue.record("Expected BluetoothCoordinatorError.connectionRejected, got \(String(describing: scaleFailures.first))")
        }

        // Force close failure on active scale driver so scaleSlot.blocked becomes true.
        box.latestScale?.failClose = true
        do {
            try await bridge.shutdown()
            Issue.record("Expected shutdown() to throw transportCloseFailed")
        } catch let error as BluetoothCoordinatorError {
            if case .transportCloseFailed = error {
                // expected
            } else {
                Issue.record("Expected transportCloseFailed, got \(error)")
            }
        }

        // Subsequent connectScale MUST throw exact BluetoothCoordinatorError.scaleSlotBlocked.
        do {
            try await bridge.connectScale(address: s2, protocolId: BookooScaleProtocolAdapter.id)
            Issue.record("Expected scaleSlotBlocked")
        } catch let error as BluetoothCoordinatorError {
            #expect(error == .scaleSlotBlocked)
        }
    }

    // 13. Round 3/4 Important: shutdown() propagates transportCloseFailed for BOTH scale and coffee close
    //     failures, and a coffee close failure still executes detachScaleDriver().
    @Test
    func shutdownPropagatesTransportCloseFailure() async throws {
        // Case A: scale driver close fails.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)
            let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
            scaleDriver.failClose = true

            var caughtCloseError = false
            do {
                try await bridge.shutdown()
            } catch let error as BluetoothCoordinatorError {
                if case .transportCloseFailed = error {
                    caughtCloseError = true
                }
            }
            #expect(caughtCloseError == true)
            #expect((box.coffee?.closedCount() ?? 0) >= 1)
            #expect(scaleDriver.closedCount() >= 1)
        }

        // Case B: coffee driver close fails -> MUST still run detachScaleDriver() and propagate error.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, coordinator, box) = try await makeBridge(dir: dir, clock: clock)
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)
            let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
            let coffeeDriver = try #require(box.coffee)
            coffeeDriver.failClose = true
            let scaleClosesBefore = scaleDriver.closedCount()

            var caughtCloseError = false
            do {
                try await bridge.shutdown()
            } catch let error as BluetoothCoordinatorError {
                if case .transportCloseFailed = error {
                    caughtCloseError = true
                }
            }
            #expect(caughtCloseError == true)
            #expect(coffeeDriver.closedCount() >= 1)
            // scaleSession.disconnect() closes scaleDriver once, and coordinator.detachScaleDriver()
            // closes the coordinator slot a second time even after detachCoffeeDriver() threw.
            #expect(scaleDriver.closedCount() == scaleClosesBefore + 2)
            #expect(await coordinator.canReplaceScale() == true)
        }
    }

    // 14. Round 4 Important #1: post-await DeviceConnectionGate re-check in connectScale & connectCoffee
    //     prevents tearing down an active extraction pipeline when startExtraction interleaves during await.
    @Test
    func connectScaleAndConnectCoffeeRecheckExtractionGateAfterAwait() async throws {
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex

        // Part A: connectScale interleaved with startExtraction right after validateCanReplaceScale().
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                allowedStartFrames: [startHex]
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            let initialScaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
            let scalesBefore = box.scales.count

            // Deliver fresh idle + fresh weight so startExtraction(weightProfile) succeeds immediately.
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            let scaleBinding = BookooScaleProtocolAdapter.binding!
            initialScaleDriver.notify(
                bytes: bookooWeightFrame(grams: 12.0),
                endpoint: GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID),
                atMs: clock.now()
            )
            #expect(await waitUntilCondition(bridge) { b in
                let snap = b.snapshot()
                return snap.scaleObservation != nil && snap.coffeeAtMs != nil
            })

            let weightProfile = CurveProfile(
                id: "test-weight-race",
                name: "Test Weight Race",
                endMode: "WEIGHT",
                targetHundredthsGram: 3600,
                parameters: params,
                compensationHundredthsGram: 0,
                scaleMode: true
            )
            await bridge.setTestAfterValidateCanReplaceScale {
                bridge.setTestAfterValidateCanReplaceScale(nil)
                let startErr = await bridge.startExtraction(profile: weightProfile)
                #expect(startErr == nil)
            }

            do {
                try await bridge.connectScale(
                    address: UUID().uuidString,
                    protocolId: BookooScaleProtocolAdapter.id
                )
                Issue.record("Expected connectScale to throw extractionInProgress after interleaved startExtraction")
            } catch let error as BluetoothCoordinatorError {
                #expect(error == .extractionInProgress(.starting))
            }

            // Existing scale pipeline & active extraction MUST remain completely intact!
            #expect(initialScaleDriver.closedCount() == 0)
            #expect(box.scales.count == scalesBefore)
            let afterSnap = await bridge.snapshot()
            #expect(afterSnap.shotState == .starting)
            #expect(afterSnap.scaleState == .ready)
            try await bridge.shutdown()
        }

        // Part B: connectCoffee interleaved with startExtraction right after attachCoffeeDriver().
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                allowedStartFrames: [startHex]
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().coffeeAtMs != nil
            })

            let flowProfile = CurveProfile(
                id: "test-flow-race",
                name: "Test Flow Race",
                endMode: "VOLUME",
                targetHundredthsGram: 0,
                parameters: params,
                compensationHundredthsGram: 0,
                scaleMode: false
            )
            await bridge.setTestAfterAttachCoffeeDriver {
                bridge.setTestAfterAttachCoffeeDriver(nil)
                let startErr = await bridge.startExtraction(profile: flowProfile)
                #expect(startErr == nil)
            }

            let otherCoffeeID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!.uuidString
            do {
                try await bridge.connectCoffee(address: otherCoffeeID, password: "123456")
                Issue.record("Expected connectCoffee to throw extractionInProgress after interleaved startExtraction")
            } catch let error as BluetoothCoordinatorError {
                #expect(error == .extractionInProgress(.starting))
            }

            // Active coffee connection & extraction MUST remain intact (zero close, zero second connect),
            // AND coordinator.coffeeOwner MUST be genuinely restored to the active coffee machine/generation!
            #expect(box.coffee?.closedCount() == 0)
            #expect(box.coffee?.connectGenerations().count == 1)
            let restoredOwner = await bridge.coordinator.activeCoffeeOwnerSnapshotForTesting
            #expect(restoredOwner?.address == coffeeID.uuidString)
            #expect(restoredOwner?.generation == 1)
            let afterSnap = await bridge.snapshot()
            #expect(afterSnap.coffeeState == .ready)
            #expect(afterSnap.coffeeAddress == coffeeID.uuidString)
            #expect(afterSnap.shotState == .starting)
            try await bridge.shutdown()
        }
    }

    // 15. Round 4 Important #2: clearing machineWriteRecovery via cancelPreheat() or
    //     enterSleep(cancelPreheatFirst: true) after a .ready disk clear failure MUST reset
    //     brewRecoveryClearFailed so subsequent normal writes do not falsely report UNKNOWN.
    @Test
    func cancelPreheatAndEnterSleepResetBrewRecoveryClearFailed() async throws {
        // Part A: .ready clear fails -> disk recovers -> cancelPreheat() succeeds -> subsequent
        //         writeSetting and startPreheat must NOT report unknownWriteKind or preheatRecoveryUnknown.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

            #expect(await bridge.startPreheat(targetC: 94, profileId: "factory-v3-001") == nil)
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .waitingTemp
            })

            // Block durable clear so .ready sets brewRecoveryClearFailed = true.
            let writeRecordURL = dir.appendingPathComponent("machine_write_recovery.json")
            try? FileManager.default.removeItem(at: writeRecordURL)
            try FileManager.default.createDirectory(at: writeRecordURL, withIntermediateDirectories: true)

            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .ready
            })
            let failedClearSnap = await bridge.snapshot()
            #expect(failedClearSnap.unknownWriteKind == .brewWait)
            #expect(failedClearSnap.preheatRecoveryUnknown == true)

            // Disk recovers -> cancelPreheat() clears machineWriteRecovery and MUST reset brewRecoveryClearFailed.
            try FileManager.default.removeItem(at: writeRecordURL)
            let writesBeforeCancel = box.coffee?.recordedWrites().count ?? 0
            #expect(await bridge.cancelPreheat() == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                (box.coffee?.recordedWrites().count ?? 0) > writesBeforeCancel
            })
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .idle
            })
            let afterCancel = await bridge.snapshot()
            #expect(afterCancel.unknownWriteKind == nil)
            #expect(afterCancel.preheatRecoveryUnknown == false)

            // Subsequent normal writeSetting (in-flight, awaiting readback) MUST NOT report UNKNOWN.
            #expect(await bridge.writeSetting(.brewTemperature(celsius: 95)) == nil)
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.settingsTrackerStateForTesting == .waitingReadback
            })
            let settingInFlight = await bridge.snapshot()
            #expect(settingInFlight.unknownWriteKind == nil)
            #expect(settingInFlight.preheatRecoveryUnknown == false)

            // Confirm writeSetting so we can also test subsequent normal startPreheat.
            box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 95), atMs: clock.now())
            #expect(await waitUntilCondition(bridge) { b in
                b.settingsTrackerStateForTesting == .confirmed
            })

            #expect(await bridge.startPreheat(targetC: 93, profileId: "factory-v3-001") == nil)
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .waitingTemp
            })
            let preheatInFlight = await bridge.snapshot()
            #expect(preheatInFlight.unknownWriteKind == nil)
            #expect(preheatInFlight.preheatRecoveryUnknown == false)
            try await bridge.shutdown()
        }

        // Part B: .ready clear fails -> disk recovers -> enterSleep(cancelPreheatFirst: true) succeeds
        //         -> chained dispatchSleepNow in-flight write MUST NOT report UNKNOWN.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

            #expect(await bridge.startPreheat(targetC: 94, profileId: "factory-v3-001") == nil)
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .waitingTemp
            })

            let writeRecordURL = dir.appendingPathComponent("machine_write_recovery.json")
            try? FileManager.default.removeItem(at: writeRecordURL)
            try FileManager.default.createDirectory(at: writeRecordURL, withIntermediateDirectories: true)

            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
            #expect(await waitUntilCondition(bridge) { b in
                b.snapshot().brewPreparationState == .ready
            })
            #expect(await bridge.snapshot().unknownWriteKind == .brewWait)

            // Restore disk -> enterSleep(cancelPreheatFirst: true) cancels preheat then dispatches sleep.
            try FileManager.default.removeItem(at: writeRecordURL)
            let writesBeforeSleep = box.coffee?.recordedWrites().count ?? 0
            #expect(await bridge.enterSleep(cancelPreheatFirst: true) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                (box.coffee?.recordedWrites().count ?? 0) == writesBeforeSleep + 1
            })
            // ACK cancel preheat write -> triggers chained dispatchSleepNow (writesBeforeSleep + 2).
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                (box.coffee?.recordedWrites().count ?? 0) == writesBeforeSleep + 2
                    && b.snapshot().brewPreparationState == .idle
            })
            // ACK sleep write and verify in-flight sleep write does NOT falsely report UNKNOWN.
            box.coffee?.completeLastWrite(.succeeded())
            #expect(await waitUntilCondition(bridge) { b in
                b.hasPendingWatchdogDeadlineForTesting
            })
            let sleepInFlight = await bridge.snapshot()
            #expect(sleepInFlight.unknownWriteKind == nil)
            #expect(sleepInFlight.preheatRecoveryUnknown == false)
            try await bridge.shutdown()
        }
    }

    // 16. Final Review Critical #2: Live BLE `.outcomeUnknown` (0x02 `.unknown` / disconnect before 0x80)
    //     MUST refuse clearing while stale or disconnected, allow clearing once reconnected + fresh 0x40 idle,
    //     sync coordinator out of `.outcomeUnknown`, and unlock subsequent startExtraction.
    @Test
    func liveOutcomeUnknownAcknowledgeRequiresFreshReadyIdleAndUnlocksNextShot() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex
        let (bridge, coordinator, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            allowedStartFrames: [startHex]
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let profile = CurveProfile(
            id: "test-unknown-shot",
            name: "Test Unknown Shot",
            endMode: "VOLUME",
            targetHundredthsGram: 0,
            parameters: params,
            compensationHundredthsGram: 0,
            scaleMode: false
        )

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.startExtraction(profile: profile) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) > writesBefore
        })
        // 0x02 write completes as `.unknown` before any 0x80 extraction frame arrives -> `.outcomeUnknown`.
        box.coffee?.completeLastWrite(.unknown(reason: "ble write status lost"))
        let unknownSnap = await waitUntil(bridge) { $0.shotState == .outcomeUnknown }
        #expect(unknownSnap.shotState == .outcomeUnknown)
        #expect(unknownSnap.shotRecoveryUnknown == true)
        #expect(await coordinator.extractionState == .outcomeUnknown)

        // Safety #1: stale 0x40 idle (>1500ms old) MUST still reject manual acknowledgement.
        clock.advance(by: 2_000)
        let staleErr = await bridge.acknowledgeUnknownOutcome()
        #expect(staleErr == ShotRecoveryGate.Block.idleNotFresh.rawValue)
        #expect(await bridge.snapshot().shotState == .outcomeUnknown)

        // Safety #2: disconnected/failed machine MUST reject manual acknowledgement.
        let activeGen = box.coffee?.connectGenerations().last ?? 1
        box.coffee?.events.onDisconnected(activeGen, "link dropped")
        let disconnectedSnap = await waitUntil(bridge) { $0.coffeeState == .disconnected || $0.coffeeState == .failed }
        #expect(disconnectedSnap.coffeeState == .disconnected || disconnectedSnap.coffeeState == .failed)
        let disconnectedErr = await bridge.acknowledgeUnknownOutcome()
        #expect(disconnectedErr == ShotRecoveryGate.Block.deviceMismatch.rawValue || disconnectedErr == ShotRecoveryGate.Block.idleNotFresh.rawValue)
        #expect(disconnectedErr != ShotRecoveryGate.Block.extractionUnsettled.rawValue)
        #expect(await bridge.snapshot().shotState == .outcomeUnknown)

        // Reconnect SAME coffee machine, authenticate, and emit a fresh 0x40 idle frame.
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.snapshot().coffeeAtMs == clock.now() && b.snapshot().coffeeState == .ready
        })
        // ExtractionController stays in `.outcomeUnknown` (lastActiveFrame == nil) awaiting explicit confirmation.
        #expect(await bridge.snapshot().shotState == .outcomeUnknown)

        // Explicit manual acknowledgement MUST now succeed, transition to `.endedObserved`, and sync coordinator!
        let ackErr = await bridge.acknowledgeUnknownOutcome()
        #expect(ackErr == nil)
        let clearedSnap = await bridge.tick()
        #expect(clearedSnap.shotState == .endedObserved)
        #expect(clearedSnap.shotRecoveryUnknown == false)
        #expect(await coordinator.extractionState == .endedObserved)

        // Subsequent extraction MUST succeed cleanly!
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { b in
            b.snapshot().coffeeAtMs == clock.now()
        })
        #expect(await bridge.startExtraction(profile: profile) == nil)
        try await bridge.shutdown()
    }

    // 17. Final Review Important #2: LiveRuntimeSnapshot.lastMessageSeq increments monotonically on errors,
    //     and clearLastMessage() clears lastMessage without decrementing lastMessageSeq so banners never resurrect.
    @Test
    func lastMessageSeqMonotonicallyIncrementsAndClearLastMessagePreventsResurrection() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let initial = await bridge.snapshot()
        #expect(initial.lastMessage == nil)
        #expect(initial.lastMessageSeq == 0)

        // First error bumps lastMessageSeq -> 1.
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)
        box.coffee?.completeLastWrite(.failed(reason: "gatt write error 1"))
        let firstErrSnap = await waitUntil(bridge) { $0.lastMessage == "gatt write error 1" }
        #expect(firstErrSnap.lastMessage == "gatt write error 1")
        #expect(firstErrSnap.lastMessageSeq == 1)

        // Dismissing clears lastMessage without resetting lastMessageSeq.
        await bridge.clearLastMessage()
        let afterClear = await bridge.tick()
        #expect(afterClear.lastMessage == nil)
        #expect(afterClear.lastMessageSeq == 1)

        // Second error bumps lastMessageSeq -> 2.
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 95)) == nil)
        box.coffee?.completeLastWrite(.failed(reason: "gatt write error 2"))
        let secondErrSnap = await waitUntil(bridge) { $0.lastMessage == "gatt write error 2" }
        #expect(secondErrSnap.lastMessage == "gatt write error 2")
        #expect(secondErrSnap.lastMessageSeq == 2)

        // Stale upToSeq (1 < 2) MUST NOT erase the newer error message.
        await bridge.clearLastMessage(upToSeq: 1)
        let stillVisible = await bridge.snapshot()
        #expect(stillVisible.lastMessage == "gatt write error 2")
        #expect(stillVisible.lastMessageSeq == 2)

        // Matching upToSeq (2) clears the current error cleanly.
        await bridge.clearLastMessage(upToSeq: 2)
        let afterMatchingClear = await bridge.snapshot()
        #expect(afterMatchingClear.lastMessage == nil)
        #expect(afterMatchingClear.lastMessageSeq == 2)

        try await bridge.shutdown()
    }

    // 18. Final Review Important #7: shutdown() interleaving with suspended connectCoffee/connectScale rolls back
    //     attached drivers cleanly, and post-shutdown connects are rejected without mutating coordinator ownership.
    @Test
    func shutdownDuringSuspendedConnectRollsBackAndRejectsPostShutdownConnects() async throws {
        // Part A: shutdown() completes cleanly while connectCoffee is suspended after attachCoffeeDriver.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, coordinator, box) = try await makeBridge(dir: dir, clock: clock)

            let entered = AsyncSignal()
            let release = AsyncSignal()
            await bridge.setTestAfterAttachCoffeeDriver {
                await entered.signal()
                await release.wait()
            }

            let connectTask = Task { () -> Result<Void, Error> in
                do {
                    try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }

            await entered.wait()
            try await bridge.shutdown()
            await release.signal()

            let outcome = await connectTask.value
            await bridge.setTestAfterAttachCoffeeDriver(nil)
            switch outcome {
            case .success:
                Issue.record("Expected connectCoffee to fail after concurrent shutdown()")
            case .failure(let err):
                if case BluetoothCoordinatorError.connectionRejected = err {
                    // expected
                } else {
                    Issue.record("Expected .connectionRejected, got \(err)")
                }
            }
            #expect((box.coffee?.connectGenerations().count ?? 0) == 0)
            #expect(await coordinator.activeCoffeeOwnerSnapshotForTesting == nil)

            // Post-shutdown connects MUST also be rejected cleanly without attaching.
            await #expect(throws: BluetoothCoordinatorError.connectionRejected("Bridge shut down")) {
                try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
            }
            #expect(await coordinator.activeCoffeeOwnerSnapshotForTesting == nil)
        }

        // Part B: shutdown() completes cleanly while connectScale is suspended after validateCanReplaceScale.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
            let scalesBefore = box.scales.count

            let entered = AsyncSignal()
            let release = AsyncSignal()
            await bridge.setTestAfterValidateCanReplaceScale {
                await entered.signal()
                await release.wait()
            }

            let connectTask = Task { () -> Result<Void, Error> in
                do {
                    try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
                    return .success(())
                } catch {
                    return .failure(error)
                }
            }

            await entered.wait()
            try await bridge.shutdown()
            await release.signal()

            let outcome = await connectTask.value
            await bridge.setTestAfterValidateCanReplaceScale(nil)
            switch outcome {
            case .success:
                Issue.record("Expected connectScale to fail after concurrent shutdown()")
            case .failure(let err):
                if case BluetoothCoordinatorError.connectionRejected = err {
                    // expected
                } else {
                    Issue.record("Expected .connectionRejected, got \(err)")
                }
            }
            #expect(box.scales.count == scalesBefore)

            await #expect(throws: BluetoothCoordinatorError.connectionRejected("Bridge shut down")) {
                try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
            }
        }
    }

    // 19. Task 8 TDD: custom pressure & custom flow slot-7 permit gating + invalid/unpermitted rejection.
    @Test
    func customStartPermitsAllowValidatedSlot7AndRejectInvalidOrUnpermittedFrames() async throws {
        let customPressureParams = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 50, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 200, firstDurationSeconds: 0, secondFlowTenths: 300, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let customFlowParams = StartParameters(
            pressureLogic: false, variableFlowLogic: true, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 40, firstSegmentFlowMode: true, preinfusionSeconds: 0,
            target1: 40, target2: 40, target3: 0, target4: 0,
            firstFlowTenths: 200, firstDurationSeconds: 0, secondFlowTenths: 200, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let wrongSlotFlowParams = StartParameters(
            pressureLogic: false, variableFlowLogic: true, segmentCount: 2, slot: 1,
            temperatureC: 92, maximumWaterMl: 40, firstSegmentFlowMode: true, preinfusionSeconds: 0,
            target1: 40, target2: 40, target3: 0, target4: 0,
            firstFlowTenths: 200, firstDurationSeconds: 0, secondFlowTenths: 200, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let unpermittedPressureParams = StartParameters(
            pressureLogic: false, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 50, firstSegmentFlowMode: false, preinfusionSeconds: 0,
            target1: 40, target2: 80, target3: 0, target4: 0,
            firstFlowTenths: 200, firstDurationSeconds: 0, secondFlowTenths: 300, thirdFlowTenths: 0, fourthFlowTenths: 0
        )

        // Subcase A: unpermitted pressure & wrong-slot flow MUST be rejected with zero 0x02 writes.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customPressureStartPermit: { $0 == customPressureParams },
                customCurveStartPermit: { $0 == customFlowParams || $0 == wrongSlotFlowParams }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            let writesBefore = box.coffee?.recordedWrites().count ?? 0

            let unpermittedProfile = CurveProfile(
                id: "draft-unpermitted", name: "Unpermitted", endMode: "VOLUME",
                targetHundredthsGram: 0, parameters: unpermittedPressureParams,
                compensationHundredthsGram: 0, scaleMode: false
            )
            #expect(await bridge.startExtraction(profile: unpermittedProfile) != nil)

            let wrongSlotProfile = CurveProfile(
                id: "draft-wrong-slot", name: "Wrong Slot", endMode: "VOLUME",
                targetHundredthsGram: 0, parameters: wrongSlotFlowParams,
                compensationHundredthsGram: 0, scaleMode: false
            )
            #expect(await bridge.startExtraction(profile: wrongSlotProfile) != nil)

            _ = await bridge.tick()
            #expect((box.coffee?.recordedWrites().count ?? 0) == writesBefore)

            // Permitted slot-7 custom pressure profile MUST emit 0x02 start frame.
            let pressureProfile = CurveProfile(
                id: "draft-pressure-ok", name: "Pressure OK", endMode: "VOLUME",
                targetHundredthsGram: 0, parameters: customPressureParams,
                compensationHundredthsGram: 0, scaleMode: false
            )
            #expect(await bridge.startExtraction(profile: pressureProfile) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
            })
            #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x02)
            #expect(box.coffee?.recordedWrites().last?.frame?.bytes.count == 20)
            try await bridge.shutdown()
        }

        // Subcase B: permitted slot-7 custom flow profile MUST emit 0x02 start frame.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customCurveStartPermit: { $0 == customFlowParams }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            let writesBefore = box.coffee?.recordedWrites().count ?? 0

            let flowProfile = CurveProfile(
                id: "draft-flow-ok", name: "Flow OK", endMode: "VOLUME",
                targetHundredthsGram: 0, parameters: customFlowParams,
                compensationHundredthsGram: 0, scaleMode: false
            )
            #expect(await bridge.startExtraction(profile: flowProfile) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
            })
            #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x02)
            #expect(box.coffee?.recordedWrites().last?.frame?.bytes.count == 20)
            try await bridge.shutdown()
        }
    }

    // 20. Task 8 TDD: 2-pour sequence runs pour 0 -> rest (keeps recovery armed) -> pour 1 -> completed.
    @Test
    func sequenceExecutionRunsMultiplePoursAndKeepsCoordinatorLockedDuringRest() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, coordinator, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let startWritesBefore = countStartFrames(box.coffee)
        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == startWritesBefore + 1
        })
        box.coffee?.completeLastWrite(.succeeded())
        let pour0Active = await waitUntil(bridge) { $0.shotState == .running && $0.sequenceStatus?.currentRunIndex == 0 }
        #expect(pour0Active.sequenceStatus?.phase == .pouring)

        // Emit active 0x80 frame, then consecutive 0x40 idle frames (>2.8s) to finish Pour 0 cleanly.
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
        }
        let resting = await waitUntil(bridge) { $0.sequenceStatus?.phase == .resting }
        #expect(resting.sequenceStatus?.phase == .resting)
        #expect(resting.shotState == .running)
        #expect(resting.shotRecoveryUnknown == false)
        #expect(await coordinator.extractionState == .running)
        #expect(countStartFrames(box.coffee) == startWritesBefore + 1)

        // Advance past cycle period (12s) with fresh target-temp idle -> Pour 1 dispatches automatically!
        clock.advance(by: 13_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == startWritesBefore + 2
        })
        box.coffee?.completeLastWrite(.succeeded())
        let pour1Active = await waitUntil(bridge) { $0.sequenceStatus?.currentRunIndex == 1 && $0.sequenceStatus?.phase == .pouring }
        #expect(pour1Active.sequenceStatus?.phase == .pouring)

        // Finish Pour 1 -> sequence completes, recovery clears, coordinator unlocks.
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
        }
        let done = await waitUntil(bridge) { $0.sequenceStatus == nil && $0.shotState == .endedObserved }
        #expect(done.shotState == .endedObserved)
        #expect(done.shotRecoveryUnknown == false)
        #expect(done.sequenceTerminalReason == SequenceExecutionController.reasonCompleted)
        #expect(await coordinator.extractionState == .endedObserved)
        try await bridge.shutdown()
    }

    // 21. Task 8 TDD: mid-sequence OUTCOME_UNKNOWN aborts remaining pours with zero subsequent starts.
    @Test
    func sequenceExecutionAbortsOnOutcomeUnknownWithZeroSubsequentStarts() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, coordinator, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let startWritesBefore = countStartFrames(box.coffee)
        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == startWritesBefore + 1
        })
        box.coffee?.completeLastWrite(.unknown(reason: "ble status lost"))
        let unknownSnap = await waitUntil(bridge) { $0.shotState == .outcomeUnknown }
        #expect(unknownSnap.shotState == .outcomeUnknown)
        #expect(unknownSnap.shotRecoveryUnknown == true)
        #expect(await coordinator.extractionState == .outcomeUnknown)

        // Advance well past rest timeout and feed fresh idle frames -> ZERO Run 1 start frames emitted.
        for _ in 0..<4 {
            clock.advance(by: 5_000)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
        }
        #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
        try await bridge.shutdown()
    }

    // 22. Task 8 TDD: mid-sequence disconnect & 90s rest timeout abort immediately with zero subsequent starts.
    @Test
    func sequenceExecutionAbortsOnDisconnectAndRestTimeoutWithZeroSubsequentStarts() async throws {
        // Case A: disconnect during inter-pour rest.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let sequence = makeTwoPourSequence(tempC: 92)
            let allowedParams = Set(sequence.buildRuns().map(\.parameters))
            let (bridge, coordinator, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customCurveStartPermit: { allowedParams.contains($0) }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

            let startWritesBefore = countStartFrames(box.coffee)
            #expect(await bridge.startSequence(document: sequence) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                countStartFrames(box.coffee) == startWritesBefore + 1
            })
            box.coffee?.completeLastWrite(.succeeded())
            _ = await waitUntil(bridge) { $0.shotState == .running }
            box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
            for _ in 0..<8 {
                clock.advance(by: 500)
                box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
                _ = await bridge.tick()
            }
            let resting = await waitUntil(bridge) { $0.sequenceStatus?.phase == .resting }
            #expect(resting.sequenceStatus?.phase == .resting)

            let activeGen = box.coffee?.connectGenerations().last ?? 1
            box.coffee?.events.onDisconnected(activeGen, "link dropped during rest")
            let aborted = await waitUntil(bridge) { $0.shotState == .outcomeUnknown }
            #expect(aborted.shotState == .outcomeUnknown)
            #expect(aborted.shotRecoveryUnknown == true)
            #expect(aborted.sequenceTerminalReason == SequenceExecutionController.reasonInterPourDisconnected)
            #expect(await coordinator.extractionState == .outcomeUnknown)

            clock.advance(by: 95_000)
            _ = await bridge.tick()
            #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
            try await bridge.shutdown()
        }

        // Case B: 90s rest temperature timeout while Studio Mode boiler stays cold.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let sequence = makeTwoPourSequence(tempC: 92)
            let allowedParams = Set(sequence.buildRuns().map(\.parameters))
            let (bridge, coordinator, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customCurveStartPermit: { allowedParams.contains($0) }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

            let startWritesBefore = countStartFrames(box.coffee)
            #expect(await bridge.startSequence(document: sequence) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                countStartFrames(box.coffee) == startWritesBefore + 1
            })
            box.coffee?.completeLastWrite(.succeeded())
            box.coffee?.autoAckWrite = true
            _ = await waitUntil(bridge) { $0.shotState == .running }
            box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
            for _ in 0..<8 {
                clock.advance(by: 500)
                box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
                _ = await bridge.tick()
            }
            let resting = await waitUntil(bridge) { $0.sequenceStatus?.phase == .resting }
            #expect(resting.sequenceStatus?.phase == .resting)

            // Keep acknowledging optional 0x11 brewWait writes while boiler remains cold at 80.00C past 90s deadline.
            clock.advance(by: 13_000)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
            _ = await bridge.tick()
            clock.advance(by: 91_000)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
            let timedOut = await waitUntil(bridge) { $0.sequenceStatus == nil }
            #expect(timedOut.sequenceTerminalReason == SequenceExecutionController.reasonInterPourTempTimeout)
            #expect(timedOut.shotState == .endedObserved)
            #expect(await coordinator.extractionState == .endedObserved)
            #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
            box.coffee?.autoAckWrite = false
            try await bridge.shutdown()
        }
    }

    // 23. Review Fix Important #7(a): inter-pour 0x11 brewWait returning .unknown keeps durable
    //     machineWriteRecovery armed, aborts sequence as .outcomeUnknown, and emits zero subsequent 0x02 starts.
    @Test
    func sequenceExecutionAbortsOnInterPourBrewWaitUnknownAndRetainsRecovery() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, coordinator, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let startWritesBefore = countStartFrames(box.coffee)
        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == startWritesBefore + 1
        })
        box.coffee?.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.shotState == .running }

        // Complete Pour 0 while emitting cold 80.00°C idle frames so entering .resting issues 0x11 brewWait.
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
            _ = await bridge.tick()
        }
        #expect(await waitUntilCondition(bridge) { _ in
            box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x11
        })
        box.coffee?.completeLastWrite(.unknown(reason: "brewWait write status lost"))

        let aborted = await waitUntil(bridge) { $0.shotState == .outcomeUnknown && $0.sequenceStatus == nil }
        #expect(aborted.shotState == .outcomeUnknown)
        #expect(aborted.shotRecoveryUnknown == true)
        #expect(aborted.unknownWriteKind == .brewWait)
        #expect(aborted.sequenceTerminalReason == SequenceExecutionController.reasonInterPourPreheatUnknown)
        #expect(await coordinator.extractionState == .outcomeUnknown)

        clock.advance(by: 20_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
        try await bridge.shutdown()
    }

    // 24. Review Fix Important #7(b): blocking alarm during sequence halts immediately with zero subsequent 0x02 starts.
    @Test
    func sequenceExecutionAbortsOnBlockingAlarmWithZeroSubsequentStarts() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let startWritesBefore = countStartFrames(box.coffee)
        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == startWritesBefore + 1
        })
        box.coffee?.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.shotState == .running }

        // Complete Pour 0 cleanly into .resting, then raise blocking alarm C1 (bit 0 = 0x0001).
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
        }
        let resting = await waitUntil(bridge) { $0.sequenceStatus?.phase == .resting }
        #expect(resting.sequenceStatus?.phase == .resting)

        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, alarmBits: 0x0001), atMs: clock.now())
        let aborted = await waitUntil(bridge) { $0.sequenceStatus == nil }
        #expect(aborted.sequenceTerminalReason == "alarm")
        #expect(aborted.shotState == .endedObserved)

        // Advance well past cycle period -> ZERO Run 1 start frames emitted.
        clock.advance(by: 15_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, alarmBits: 0x0001), atMs: clock.now())
        _ = await bridge.tick()
        #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
        try await bridge.shutdown()
    }

    // 25. Review Fix Important #7(c): scaleMode sequence subtracts un-tared container baseline,
    //     stops on net target weight (not raw weight), and aborts safely on scale disconnect.
    @Test
    func sequenceExecutionScaleModeUsesNetBaselineAndAbortsOnScaleDisconnect() async throws {
        // Subcase A: un-tared 150.0g carafe with 30.0g target does NOT stop prematurely,
        //            and scale disconnect immediately aborts with SCALE_UNAVAILABLE and zero Run 1 starts.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let sequence = makeTwoPourSequence(tempC: 92)
            let allowedParams = Set(sequence.buildRuns().map(\.parameters))
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customCurveStartPermit: { allowedParams.contains($0) }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
            let scaleBinding = BookooScaleProtocolAdapter.binding!
            let scaleNotify = GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID)

            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            scaleDriver.notify(bytes: bookooWeightFrame(grams: 150.0), endpoint: scaleNotify, atMs: clock.now())
            _ = await waitUntil(bridge) { $0.scaleObservation?.hundredthsGram == 15_000 }

            let startWritesBefore = countStartFrames(box.coffee)
            #expect(await bridge.startSequence(
                document: sequence,
                totalTargetHundredthsGram: 3_000,
                scaleMode: true
            ) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                countStartFrames(box.coffee) == startWritesBefore + 1
            })
            box.coffee?.completeLastWrite(.succeeded())
            _ = await waitUntil(bridge) { $0.shotState == .running }

            // Raw 155.0g (net 5.0g < 30.0g target) MUST keep pouring cleanly.
            scaleDriver.notify(bytes: bookooWeightFrame(grams: 155.0), endpoint: scaleNotify, atMs: clock.now())
            let stillPouring = await bridge.tick()
            #expect(stillPouring.sequenceStatus?.phase == .pouring)
            #expect(stillPouring.sequenceTerminalReason == nil)

            // Disconnect scale mid-sequence -> immediate stop request with SCALE_UNAVAILABLE, zero Run 1 starts.
            let activeScaleGen = scaleDriver.connectGenerations().last ?? 1
            scaleDriver.events.onDisconnected(activeScaleGen, "scale dropped")
            let stopping = await waitUntil(bridge) { $0.sequenceStatus?.phase == .stopping || $0.sequenceStatus == nil }
            #expect(stopping.sequenceStatus?.phase == .stopping || stopping.sequenceStatus == nil)

            // Wait for 5-byte 0x02 stop frame, ACK it, then emit >2.8s idle frames to confirm stop.
            #expect(await waitUntilCondition(bridge) { _ in
                box.coffee?.recordedWrites().contains(where: { $0.frame?.bytes.first == 0x02 && $0.frame?.bytes.count == 5 }) == true
            })
            box.coffee?.completeLastWrite(.succeeded())
            for _ in 0..<8 {
                clock.advance(by: 500)
                box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
                _ = await bridge.tick()
            }
            let ended = await waitUntil(bridge) { $0.sequenceStatus == nil }
            #expect(ended.sequenceStatus == nil)
            #expect(ended.sequenceTerminalReason == StopReason.scaleUnavailable.rawValue)
            clock.advance(by: 15_000)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            _ = await bridge.tick()
            #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
            try await bridge.shutdown()
        }

        // Subcase B: net weight reaching 30.5g above 150.0g baseline (180.5g raw) triggers TARGET_WEIGHT stop.
        do {
            let dir = try makeTempDir()
            defer { try? FileManager.default.removeItem(at: dir) }
            let clock = BridgeFakeClock()
            let sequence = makeTwoPourSequence(tempC: 92)
            let allowedParams = Set(sequence.buildRuns().map(\.parameters))
            let (bridge, _, box) = try await makeBridge(
                dir: dir,
                clock: clock,
                customCurveStartPermit: { allowedParams.contains($0) }
            )
            try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)
            let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
            let scaleBinding = BookooScaleProtocolAdapter.binding!
            let scaleNotify = GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID)

            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
            scaleDriver.notify(bytes: bookooWeightFrame(grams: 150.0), endpoint: scaleNotify, atMs: clock.now())
            _ = await waitUntil(bridge) { $0.scaleObservation?.hundredthsGram == 15_000 }

            let startWritesBefore = countStartFrames(box.coffee)
            #expect(await bridge.startSequence(
                document: sequence,
                totalTargetHundredthsGram: 3_000,
                scaleMode: true
            ) == nil)
            #expect(await waitUntilCondition(bridge) { _ in
                countStartFrames(box.coffee) == startWritesBefore + 1
            })
            box.coffee?.completeLastWrite(.succeeded())
            _ = await waitUntil(bridge) { $0.shotState == .running }

            scaleDriver.notify(bytes: bookooWeightFrame(grams: 180.5), endpoint: scaleNotify, atMs: clock.now())
            let stopping = await waitUntil(bridge) { $0.sequenceStatus?.phase == .stopping || $0.sequenceStatus == nil }
            #expect(stopping.sequenceStatus?.phase == .stopping || stopping.sequenceStatus == nil)
            // Late scale disconnect and blocking alarm while already `.stopping` MUST NOT overwrite TARGET_WEIGHT.
            let activeScaleGen = scaleDriver.connectGenerations().last ?? 1
            scaleDriver.events.onDisconnected(activeScaleGen, "late scale drop while stopping")
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, alarmBits: 0x0001), atMs: clock.now())
            _ = await bridge.tick()
            #expect(await waitUntilCondition(bridge) { _ in
                box.coffee?.recordedWrites().contains(where: { $0.frame?.bytes.first == 0x02 && $0.frame?.bytes.count == 5 }) == true
            })
            box.coffee?.completeLastWrite(.succeeded())
            for _ in 0..<8 {
                clock.advance(by: 500)
                box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
                _ = await bridge.tick()
            }
            let ended = await waitUntil(bridge) { $0.sequenceStatus == nil }
            #expect(ended.sequenceStatus == nil)
            #expect(ended.sequenceTerminalReason == StopReason.targetWeight.rawValue)
            #expect(countStartFrames(box.coffee) == startWritesBefore + 1)
            try await bridge.shutdown()
        }
    }

    // 26. Round 2 Fix: terminating a sequence while inter-pour 0x11 brewWait is still in-flight
    //     keeps in-flight busy tracking accurate (no false UNKNOWN) and automatically emits 0x11(0)
    //     once the in-flight 0x11 succeeds.
    @Test
    func sequenceEndWhileInterPourBrewWaitInFlightDefersCancelUntilAck() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in countStartFrames(box.coffee) == 1 })
        box.coffee?.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.shotState == .running }

        // Complete Pour 0 while emitting cold 80.00°C idle frames so .resting sends 0x11 brewWait(targetC).
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
            _ = await bridge.tick()
        }
        #expect(await waitUntilCondition(bridge) { _ in
            box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x11
        })
        let brewWaitWritesBeforeStop = box.coffee?.recordedWrites().filter { $0.frame?.bytes.first == 0x11 }.count ?? 0
        #expect(brewWaitWritesBeforeStop == 1)

        // Stop sequence while 0x11 brewWait(targetC) is STILL in-flight.
        await bridge.stopSequence(reason: StopReason.manual.rawValue)
        let afterStopSnap = await bridge.tick()
        #expect(afterStopSnap.sequenceStatus == nil)
        #expect(afterStopSnap.unknownWriteKind == nil)
        #expect(afterStopSnap.sequenceTerminalReason == StopReason.manual.rawValue)

        // Complete the in-flight 0x11(targetC) with .succeeded() -> deferred 0x11(0) cancel MUST auto-emit.
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { _ in
            let writes = box.coffee?.recordedWrites().filter { $0.frame?.bytes.first == 0x11 } ?? []
            return writes.count == 2 && writes.last?.frame?.bytes[3] == 0
        })
        let duringCancelSnap = await bridge.tick()
        #expect(duringCancelSnap.unknownWriteKind == nil)

        // ACK cancel 0x11(0) -> recovery clears cleanly with zero UNKNOWN warning.
        box.coffee?.completeLastWrite(.succeeded())
        let settled = await bridge.tick()
        #expect(settled.unknownWriteKind == nil)
        #expect(settled.shotRecoveryUnknown == false)
        try await bridge.shutdown()
    }

    // 27. Round 3 Fix: 0x11 brewWait callback arriving reentrantly during terminal `await seq.*`
    //     suspension is drained synchronously after `consumeInterPourPreheatForCancel()`, so
    //     `interPourPreheatInFlight` never sticks `true` and `0x11(0)` cancel emits immediately.
    @Test
    func sequenceTerminalReentrantBrewWaitAckDrainsAndCancelsImmediately() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let sequence = makeTwoPourSequence(tempC: 92)
        let allowedParams = Set(sequence.buildRuns().map(\.parameters))
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            customCurveStartPermit: { allowedParams.contains($0) }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        #expect(await bridge.startSequence(document: sequence) == nil)
        #expect(await waitUntilCondition(bridge) { _ in countStartFrames(box.coffee) == 1 })
        box.coffee?.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.shotState == .running }

        // Complete Pour 0 while emitting cold 80.00°C idle frames so .resting sends 0x11 brewWait(targetC).
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 8, elapsedSeconds: 3, waterTenths: 120, tempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        for _ in 0..<8 {
            clock.advance(by: 500)
            box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 8000), atMs: clock.now())
            _ = await bridge.tick()
        }
        #expect(await waitUntilCondition(bridge) { _ in
            box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x11
        })

        // Inject reentrant 0x11 completion inside the terminal `await` window while `activeSequence === seq`.
        let injected = AsyncSignal()
        await bridge.setTestBeforeSequenceTerminalCommit {
            bridge.setTestBeforeSequenceTerminalCommit(nil)
            box.coffee?.completeLastWrite(.succeeded())
            // Give the driver callback hop a moment to land on @HoyiSessionActor before resuming terminal commit.
            for _ in 0..<40 {
                if bridge.hasPendingInterPourPreheatOutcomeForTesting { break }
                try? await Task.sleep(for: .milliseconds(2))
            }
            await injected.signal()
        }

        await bridge.stopSequence(reason: StopReason.manual.rawValue)
        await injected.wait()

        // Synchronous terminal drain MUST have cleared `interPourPreheatInFlight` & pending outcome
        // AND immediately emitted the 0x11(0) cancel write (not waited for a nonexistent future callback!).
        #expect(await bridge.interPourPreheatInFlightForTesting == false)
        #expect(await bridge.hasPendingInterPourPreheatOutcomeForTesting == false)
        #expect(await waitUntilCondition(bridge) { _ in
            let writes = box.coffee?.recordedWrites().filter { $0.frame?.bytes.first == 0x11 } ?? []
            return writes.count == 2 && writes.last?.frame?.bytes[3] == 0
        })

        // ACK cancel 0x11(0) -> zero UNKNOWN warnings and machineWriteRecovery cleared cleanly.
        box.coffee?.completeLastWrite(.succeeded())
        let settled = await bridge.tick()
        #expect(settled.unknownWriteKind == nil)
        #expect(settled.shotRecoveryUnknown == false)
        try await bridge.shutdown()
    }

    private func makeTwoPourSequence(tempC: Int) -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "Two Pour Test",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: CurveSequenceDocument.AutoPourConfig(
                pours: 2,
                waterPerPourMl: 30,
                firstPourMl: nil,
                flowTenthsMlPerSecond: 40,
                cycleEverySeconds: 12,
                firstCycleSeconds: nil,
                startTemperatureC: tempC,
                laterTemperatureC: nil,
                changeAtPour: 2,
                doseTenthsGram: 150
            )
        )
    }

    private func countStartFrames(_ driver: BridgeScriptedDriver?) -> Int {
        guard let driver else { return 0 }
        return driver.recordedWrites().filter { op in
            guard let bytes = op.frame?.bytes else { return false }
            return bytes.first == 0x02 && bytes.count == 20
        }.count
    }

    private func sampleExtractionFrame(
        slotOrPhase: UInt8,
        elapsedSeconds: UInt16,
        waterTenths: UInt16,
        tempHundredths: UInt16
    ) -> [UInt8] {
        [
            0x80, 0x00, slotOrPhase,
            UInt8((elapsedSeconds >> 8) & 0xFF), UInt8(elapsedSeconds & 0xFF),
            10,
            UInt8((waterTenths >> 8) & 0xFF), UInt8(waterTenths & 0xFF),
            UInt8((tempHundredths >> 8) & 0xFF), UInt8(tempHundredths & 0xFF),
            40,
            0x40, // valveOpen
            0x00,
        ]
    }

    private func bookooWeightFrame(grams: Double) -> [UInt8] {
        let hundredths = max(0, Int((grams * 100.0).rounded()))
        var bytes: [UInt8] = [
            0x03, 0x0B, // product/type header
            0x00, 0x00, 0x00, // timer ms
            0x01, // unit (g)
            0x2B, // '+' sign
            UInt8((hundredths >> 16) & 0xFF),
            UInt8((hundredths >> 8) & 0xFF),
            UInt8(hundredths & 0xFF),
            0x2B, 0x00, 0x00, // flow
            80, // battery %
            0x00, 0xC8, 0x03, 0x01, 0x00,
        ]
        var xor: UInt8 = 0
        for b in bytes { xor ^= b }
        bytes.append(xor)
        return bytes
    }

    private func driverBoxNotify(_ box: DriverBox, bytes: [UInt8], atMs: Int64) {
        box.coffee?.notify(bytes: bytes, atMs: atMs)
    }

    // MARK: - Live BLE Hotfix Regression Tests

    @Test("Live BLE Hotfix: writeSetting triggers +250ms 0x01 readback refresh, confirms 0x83, clears recovery, and logs redacted traces")
    func writeSettingTriggersPostWrite0x01ReadbackRefreshAndConfirms() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let traceDir = dir.appendingPathComponent("traces", isDirectory: true)
        let traceStore = TraceStore(
            directory: traceDir,
            appInfo: TraceAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "live")
        )
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock, traceStore: traceStore)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)

        // 5-byte 0x04 brewTemp setting write arrives; ACK GATT transport -> enters WAITING_READBACK and arms +250ms 0x01 refresh.
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
        })
        let settingOp = try #require(box.coffee?.recordedWrites().last)
        #expect(settingOp.frame?.bytes.first == 0x04)
        #expect(settingOp.frame?.count == 5)
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // Advance +250ms with fresh idle -> bridge MUST automatically dispatch a 15-byte 0x01 authenticated sync!
        clock.advance(by: 250)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2
        })
        let refreshOp = try #require(box.coffee?.recordedWrites().last)
        #expect(refreshOp.frame?.bytes.first == 0x01)
        #expect(refreshOp.frame?.count == 15)
        box.coffee?.completeLastWrite(.succeeded())

        // Machine responds with updated 0x83 (94°C) -> tracker confirms, recovery clears, no +1250ms second sync!
        clock.advance(by: 50)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 94), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 94 }
        #expect(confirmed.unknownWriteKind == nil)
        #expect(await bridge.settingsTrackerStateForTesting == .confirmed)

        let writesAfterConfirm = box.coffee?.recordedWrites().count ?? 0
        clock.advance(by: 1_500)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
        _ = await bridge.tick()
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesAfterConfirm)

        await traceStore.flush()
        let traceFiles = try FileManager.default.contentsOfDirectory(at: traceDir, includingPropertiesForKeys: nil)
        let traceText = try traceFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(traceText.contains("coffee.setting.write"))
        #expect(traceText.contains("coffee.setting.refresh"))
        #expect(traceText.contains("coffee.setting.readback"))
        #expect(!traceText.contains("123456"))
        try await bridge.shutdown()
    }

    @Test("Live BLE Hotfix: stale 0x83 (>180s) auto-refreshes via 0x01 before writeSetting and succeeds")
    func staleSettingsAutoRefreshesBeforeWriteSetting() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        // Advance past 180s settings freshness window while keeping idle telemetry fresh.
        clock.advance(by: 190_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let writeTask = Task {
            await bridge.writeSetting(.brewTemperature(celsius: 95))
        }

        // 1. Bridge first sends a 15-byte 0x01 stale-settings refresh (NOT 0x03 yet!).
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
        })
        let preRefreshOp = try #require(box.coffee?.recordedWrites().last)
        #expect(preRefreshOp.frame?.bytes.first == 0x01)
        #expect(preRefreshOp.frame?.count == 15)
        box.coffee?.completeLastWrite(.succeeded())

        // 2. Fresh 0x83 arrives after handoff (> handoffAt) -> stale refresh completes and 0x04 write dispatches!
        clock.advance(by: 20)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92), atMs: clock.now())
        let writeErr = await writeTask.value
        #expect(writeErr == nil)

        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2
        })
        let settingOp = try #require(box.coffee?.recordedWrites().last)
        #expect(settingOp.frame?.bytes.first == 0x04)
        #expect(settingOp.frame?.count == 5)
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // 3. Post-write +250ms 0x01 refresh runs -> machine returns 95°C -> confirmed & recovery cleared.
        clock.advance(by: 250)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 3
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 30)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 95), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.settings?.brewTemperatureC == 95 }
        #expect(confirmed.unknownWriteKind == nil)
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .confirmed })
        try await bridge.shutdown()
    }

    @Test("Live BLE Hotfix: Studio temperature mismatch returns explicit gap error & structured trace instead of opaque rejection")
    func studioTemperatureMismatchReturnsExplicitReasonAndTrace() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let traceDir = dir.appendingPathComponent("traces", isDirectory: true)
        let traceStore = TraceStore(
            directory: traceDir,
            appInfo: TraceAppInfo(versionName: "1.0.0", versionCode: 1, buildType: "live")
        )
        let clock = BridgeFakeClock()
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 92, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            traceStore: traceStore,
            allowedStartFrames: [startHex]
        )
        // Authenticate in Studio mode (flags 0x3E) with boiler at 88.0°C vs curve target 92°C.
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 88)
        let profile = CurveProfile(
            id: "studio-temp-test",
            name: "Studio 92C",
            endMode: "VOLUME",
            targetHundredthsGram: 0,
            parameters: params,
            compensationHundredthsGram: 0,
            scaleMode: false
        )

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let err = try #require(await bridge.startExtraction(profile: profile))
        #expect(err.contains("88.0°C"))
        #expect(err.contains("92°C"))
        #expect(err.contains("Studio"))
        #expect(err != "Extraction start rejected by safety gate")
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesBefore)
        #expect(await bridge.snapshot().shotRecoveryUnknown == false)

        await traceStore.flush()
        let traceFiles = try FileManager.default.contentsOfDirectory(at: traceDir, includingPropertiesForKeys: nil)
        let traceText = try traceFiles.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
        #expect(traceText.contains("coffee.start.attempt"))
        #expect(traceText.contains("coffee.start.blocked"))
        #expect(traceText.contains("studio_temp_mismatch(corrected=88.00C,target=92C)"))

        // Once boiler warms within ±1.0°C (91.5°C), startExtraction succeeds and dispatches 20-byte 0x02!
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9150), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await bridge.startExtraction(profile: profile) == nil)
        #expect(await waitUntilCondition(bridge) { _ in
            countStartFrames(box.coffee) == 1
        })
        try await bridge.shutdown()
    }

    // MARK: - Round 2 BLE Control Parity Regression Tests (C1–C4, I1–I4)

    private func sampleSleepPart1(_ schedule: WeeklySleepSchedule) -> [UInt8] {
        var enabledBits: UInt8 = 0
        for (idx, day) in schedule.days.enumerated() where day.enabled {
            enabledBits |= UInt8(0x80 >> idx)
        }
        var body: [UInt8] = [0x83, 0x40, enabledBits]
        for idx in 0..<4 {
            let t = schedule.days[idx].time
            body.append(contentsOf: [UInt8(t.sleepHour), UInt8(t.sleepMinute), UInt8(t.wakeHour), UInt8(t.wakeMinute)])
        }
        return withXor(body)
    }

    private func sampleSleepPart2(_ schedule: WeeklySleepSchedule) -> [UInt8] {
        var body: [UInt8] = [0x83, 0x80]
        for idx in 4..<7 {
            let t = schedule.days[idx].time
            body.append(contentsOf: [UInt8(t.sleepHour), UInt8(t.sleepMinute), UInt8(t.wakeHour), UInt8(t.wakeMinute)])
        }
        return withXor(body)
    }

    @Test("C1: writeWeeklySleepSchedule auto-refreshes stale >180s schedule, writes 2x 0x09, triggers +700ms 0x01 readback, and confirms")
    func weeklySleepScheduleStaleRefreshAndPostWrite0x01Readback() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock)

        let base = try WeeklySleepSchedule(days: (0..<7).map { _ in
            WeeklySleepDay(enabled: true, time: SleepDay(sleepHour: 23, sleepMinute: 0, wakeHour: 7, wakeMinute: 0))
        })
        let target = try WeeklySleepSchedule(days: (0..<7).map { _ in
            WeeklySleepDay(enabled: true, time: SleepDay(sleepHour: 22, sleepMinute: 15, wakeHour: 6, wakeMinute: 30))
        })
        box.coffee?.notify(bytes: sampleSleepPart1(base), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart2(base), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.sleepSchedule != nil }

        // Expire >180s sleep schedule freshness while keeping idle fresh.
        clock.advance(by: 190_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let writeTask = Task {
            await bridge.writeWeeklySleepSchedule(expected: base, target: target)
        }

        // 1. Pre-write 0x01 stale refresh dispatches first and waits for 0x83 + 0x83 0x40 + 0x83 0x80.
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 20)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart1(base), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart2(base), atMs: clock.now())
        #expect(await writeTask.value == nil)

        // 2. Packet 1 (0x09) -> +500ms -> Packet 2 (0x09).
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x09)
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()

        clock.advance(by: 500)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 3
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x09)
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()

        // 3. +700ms after pkt2 -> bounded 0x01 readback refresh emits!
        clock.advance(by: 700)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 4
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()

        // 4. Machine returns updated 0x83 0x40 + 0x83 0x80 -> confirms & clears recovery!
        clock.advance(by: 30)
        box.coffee?.notify(bytes: sampleSleepPart1(target), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart2(target), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.sleepSchedule == target && !$0.machineWritePendingBusy }
        #expect(confirmed.unknownWriteKind == nil)
        #expect(confirmed.sleepSchedule == target)
        try await bridge.shutdown()
    }

    @Test("C2: resetCupCount auto-refreshes stale 0x83, waits for idle cupCount==0 before 1-shot 0x01, and confirms on 0x83(0)")
    func cupResetWaitsForIdleZeroBeforeOneShot0x01AndConfirms() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, cupCount: 25)

        // Expire >180s settings while keeping idle fresh (cupCount=25).
        clock.advance(by: 190_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, cupCount: 25), atMs: clock.now())
        _ = await bridge.tick()

        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let resetTask = Task {
            await bridge.resetCupCount(expected: 25)
        }

        // 1. Pre-write 0x01 stale refresh runs first.
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 20)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92, cupCount: 25), atMs: clock.now())
        #expect(await resetTask.value == nil)

        // 2. 0x0A cup reset write dispatches and completes.
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x0A)
        box.coffee?.completeLastWrite(.succeeded())
        _ = await bridge.tick()

        // 3. Intermediate 0x40 idle with non-zero cupCount=25 MUST NOT prematurely burn the 1-shot 0x01!
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, cupCount: 25), atMs: clock.now())
        _ = await bridge.tick()
        #expect((box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2)

        // 4. Post-reset 0x40 idle with cupCount=0 triggers exactly one bounded 0x01 refresh!
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200, cupCount: 0), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 3
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())

        // 5. Machine emits 0x83 with cupCount=0 -> confirms & clears recovery!
        clock.advance(by: 30)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92, cupCount: 0), atMs: clock.now())
        let confirmed = await waitUntil(bridge) { $0.settings?.cupCount == 0 && !$0.machineWritePendingBusy }
        #expect(confirmed.unknownWriteKind == nil)
        #expect(confirmed.settings?.cupCount == 0)
        try await bridge.shutdown()
    }

    @Test("C3: writeSetting(.sleepScheduleEnabled(true)) auto-refreshes missing/stale 0x83 0x40/0x80 before sending 0x15")
    func enablingSleepScheduleAutoRefreshesMissingSchedulePartsBefore0x15() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        // Authenticate WITHOUT emitting 0x83 0x40/0x80 yet (missing sleep schedule readback).
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, flags: 0x3E)

        let plan = try WeeklySleepSchedule(days: (0..<7).map { _ in
            WeeklySleepDay(enabled: true, time: SleepDay(sleepHour: 23, sleepMinute: 0, wakeHour: 7, wakeMinute: 0))
        })
        let writesBefore = box.coffee?.recordedWrites().count ?? 0
        let writeTask = Task {
            await bridge.writeSetting(.sleepScheduleEnabled(true))
        }

        // Must send 0x01 first and wait for 0x83 + 0x83 0x40 + 0x83 0x80 before dispatching 0x15.
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 1
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 20)
        box.coffee?.notify(bytes: sampleSettingsFrame(flags: 0x3E), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart1(plan), atMs: clock.now())
        box.coffee?.notify(bytes: sampleSleepPart2(plan), atMs: clock.now())
        #expect(await writeTask.value == nil)

        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == writesBefore + 2
        })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x15)
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })
        clock.advance(by: 50)
        box.coffee?.notify(bytes: sampleSettingsFrame(flags: 0x3F), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .confirmed })
        try await bridge.shutdown()
    }

    @Test("C4: startPreheat rejects when brewHeating is off, allows re-target from .ready, consumes on brew start, and runs 600s watchdog cancel")
    func preheatGuardsRetargetConsumeAnd600sWatchdog() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let params = StartParameters(
            pressureLogic: true, variableFlowLogic: false, segmentCount: 2, slot: 7,
            temperatureC: 94, maximumWaterMl: 70, firstSegmentFlowMode: false, preinfusionSeconds: 3,
            target1: 30, target2: 90, target3: 0, target4: 0,
            firstFlowTenths: 150, firstDurationSeconds: 8, secondFlowTenths: 400, thirdFlowTenths: 0, fourthFlowTenths: 0
        )
        let startHex = try CoffeeCommands.start(params).frame.hex
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock, allowedStartFrames: [startHex])

        // 1. Brew heating OFF (flags 0x1E: studio=1, brewHeating=0) -> startPreheat rejected cleanly.
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 90, flags: 0x1E)
        let heatingOffErr = try #require(await bridge.startPreheat(targetC: 94, profileId: "p1"))
        #expect(heatingOffErr.contains("加热") || heatingOffErr.lowercased().contains("heating"))

        // Turn brewHeating ON via settings frame (flags 0x3E).
        clock.advance(by: 50)
        box.coffee?.notify(bytes: sampleSettingsFrame(flags: 0x3E, brewTempC: 90), atMs: clock.now())
        _ = await waitUntil(bridge) { $0.settings?.brewHeating == true }

        // 2. Start preheat to 93°C -> reaches .ready -> re-target to 94°C succeeds without getting stuck!
        let w0 = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.startPreheat(targetC: 93, profileId: "p1") == nil)
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 1 })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x11)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9300), atMs: clock.now())
        let ready93 = await waitUntil(bridge) { $0.brewPreparationState == .ready && $0.preheatTargetC == 93 }
        #expect(ready93.machineWritePendingBusy == false)

        // Re-target from .ready (93°C -> 94°C).
        #expect(await bridge.startPreheat(targetC: 94, profileId: "p2") == nil)
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 2 })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x11)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9400), atMs: clock.now())
        let ready94 = await waitUntil(bridge) { $0.brewPreparationState == .ready && $0.preheatTargetC == 94 }
        #expect(ready94.brewPreparationState == .ready)

        // 3. Starting extraction consumes .ready preheat back to .idle!
        let profile = CurveProfile(
            id: "p2", name: "94C", endMode: "VOLUME", targetHundredthsGram: 0,
            parameters: params, compensationHundredthsGram: 0, scaleMode: false
        )
        #expect(await bridge.startExtraction(profile: profile) == nil)
        let afterStart = await bridge.tick()
        #expect(afterStart.brewPreparationState == .idle)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 100)
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 7, elapsedSeconds: 1, waterTenths: 50, tempHundredths: 9400), atMs: clock.now())
        let runningShot = await waitUntil(bridge) { $0.shotState == .running }
        #expect(runningShot.shotState == .running)
        // ExtractionController requires >2800ms after last active valve-open frame to confirm idle end.
        clock.advance(by: 3_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9000), atMs: clock.now())
        let endedShot = await waitUntil(bridge) { $0.shotState == .endedObserved || $0.shotState == .idle }
        #expect(endedShot.shotState == .endedObserved || endedShot.shotState == .idle)

        // 4. Start another preheat (95°C) and let 600s BrewPreparationWatchdog fire -> sends 0x11(0) cancel!
        let wBeforeWatchdog = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.startPreheat(targetC: 95, profileId: "p3") == nil)
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == wBeforeWatchdog + 1 })
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()
        // Keep idle telemetry fresh right before the 600s deadline, then cross 600s -> watchdog triggers 0x11(0) cancel!
        clock.advance(by: 599_500)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9000), atMs: clock.now())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()
        clock.advance(by: 500)
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in
            (box.coffee?.recordedWrites().count ?? 0) == wBeforeWatchdog + 2
        })
        let cancelOp = try #require(box.coffee?.recordedWrites().last)
        #expect(cancelOp.frame?.bytes.first == 0x11)
        #expect(cancelOp.frame?.bytes[3] == 0x00)
        box.coffee?.completeLastWrite(.succeeded())
        try await bridge.shutdown()
    }

    @Test("I1: rapid ±1°C temp writes supersede WAITING_READBACK cleanly, non-temp gets friendly busy error, and manual resync emits 0x01 on UNKNOWN")
    func rapidTemperatureSupersedeFriendlyBusyAndManualUnknownResync() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 92)

        let w0 = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 93)) == nil)
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 1 })
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // Non-temperature write during WAITING_READBACK returns friendly busy message (NOT unknown recovery error!).
        let busyErr = try #require(await bridge.writeSetting(.light(false)))
        #expect(busyErr.contains("awaiting readback") || busyErr.contains("等待设备回读"))
        #expect(!busyErr.contains("Unresolved write requires confirmation"))

        // Rapid +1°C temperature write during WAITING_READBACK supersedes cleanly!
        #expect(await bridge.writeSetting(.brewTemperature(celsius: 94)) == nil)
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 2 })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x04)
        box.coffee?.completeLastWrite(.succeeded())
        #expect(await waitUntilCondition(bridge) { $0.settingsTrackerStateForTesting == .waitingReadback })

        // Let both automatic 0x01 sync attempts complete cleanly, then cross the 6s readback watchdog -> .unknown!
        clock.advance(by: 250)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 3 })
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()

        clock.advance(by: 1_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == w0 + 4 })
        box.coffee?.completeLastWrite(.succeeded())
        try? await Task.sleep(for: .milliseconds(20))
        _ = await bridge.tick()

        clock.advance(by: 5_000)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        let unknownSnap = await waitUntil(bridge) { $0.hasRawUnconfirmedMachineWriteForRemoteControl && $0.canResyncUnknownWrite }
        #expect(unknownSnap.unknownWriteKind == nil)
        #expect(unknownSnap.canResyncUnknownWrite == true)

        // Manual resync emits 1 bounded 0x01 and reconciles on post-sync 0x83!
        let wBeforeResync = box.coffee?.recordedWrites().count ?? 0
        #expect(await bridge.resyncUnknownMachineWrite() == nil)
        clock.advance(by: 250)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == wBeforeResync + 1 })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        clock.advance(by: 30)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 94), atMs: clock.now())
        let cleared = await waitUntil(bridge) { !$0.hasRawUnconfirmedMachineWriteForRemoteControl }
        #expect(cleared.unknownWriteKind == nil)
        #expect(cleared.hasRawUnconfirmedMachineWriteForRemoteControl == false)
        try await bridge.shutdown()
    }

    @Test("I2: initial synchronization retries one bounded 0x01 when only 0x40 idle arrives without 0x83")
    func initialSyncRetriesBounded0x01WhenOnlyIdleArrives() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)

        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == 1 })
        #expect(box.coffee?.recordedWrites().first?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())
        _ = await bridge.tick()

        // Emit only 0x40 idle (no 0x83) and advance past 1800ms initial-sync retry threshold -> must send 2nd 0x01!
        clock.advance(by: 1_900)
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9200), atMs: clock.now())
        _ = await bridge.tick()
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().count ?? 0) == 2 })
        #expect(box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x01)
        box.coffee?.completeLastWrite(.succeeded())

        // Machine now responds with 0x83 -> transitions to .ready!
        clock.advance(by: 30)
        box.coffee?.notify(bytes: sampleSettingsFrame(brewTempC: 92), atMs: clock.now())
        let ready = await waitUntil(bridge) { $0.coffeeState == .ready }
        #expect(ready.coffeeState == .ready)
        try await bridge.shutdown()
    }

    @Test("I4: standalone tare UNKNOWN can be explicitly acknowledged via acknowledgeUnknownOutcome and unlocks subsequent extraction")
    func standaloneTareUnknownAcknowledgeUnlocksExtraction() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()
        let (bridge, _, box) = try await makeBridge(dir: dir, clock: clock)

        // Connect Bookoo scale through its 3 timed init commands to .ready.
        let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
        scaleDriver.autoAckWrite = false
        let writesBeforeTare = scaleDriver.recordedWrites().count

        // Trigger standalone tare, complete write with .unknown -> enters tareStatus == .unknown!
        #expect(await bridge.tareScale() == nil)
        #expect(await waitUntilCondition(bridge) { _ in scaleDriver.recordedWrites().count == writesBeforeTare + 1 })
        scaleDriver.completeLastWrite(.unknown(reason: "ble write timeout"))
        let tareUnknown = await waitUntil(bridge) { $0.tareStatus == .unknown }
        #expect(tareUnknown.tareStatus == .unknown)

        // Explicit user acknowledgement clears standalone tare UNKNOWN back to .idle!
        #expect(await bridge.acknowledgeUnknownOutcome() == nil)
        let cleared = await bridge.tick()
        #expect(cleared.tareStatus == .idle)
        try await bridge.shutdown()
    }

    @Test("M5f: LiveRuntimeBridge propagates monotonic scaleEpoch and read-only confirmedBeverageHundredthsGram")
    func m5fScaleEpochAndConfirmedBeveragePropagation() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let clock = BridgeFakeClock()

        let params = StartParameters(
            pressureLogic: true,
            variableFlowLogic: false,
            segmentCount: 2,
            slot: 7,
            temperatureC: 93,
            maximumWaterMl: 70,
            firstSegmentFlowMode: false,
            preinfusionSeconds: 3,
            target1: 30,
            target2: 90,
            target3: 0,
            target4: 0,
            firstFlowTenths: 150,
            firstDurationSeconds: 8,
            secondFlowTenths: 400,
            thirdFlowTenths: 0,
            fourthFlowTenths: 0
        )
        let startFrame = try CoffeeCommands.start(params)
        let (bridge, _, box) = try await makeBridge(
            dir: dir,
            clock: clock,
            allowedStartFrames: [startFrame.frame.hex],
            customCurveStartPermit: { $0 == params }
        )
        try await authenticateCoffeeReady(bridge: bridge, driverBox: box, clock: clock, brewTempC: 93)
        let epochBeforeScale = await bridge.snapshot().scaleEpoch

        let scaleDriver = try await connectScaleReady(bridge: bridge, driverBox: box, clock: clock)
        let scaleBinding = BookooScaleProtocolAdapter.binding!
        let notifyEndpoint = GattEndpoint(serviceUUID: scaleBinding.serviceUUID, characteristicUUID: scaleBinding.notifyUUID)
        let epochReady = await bridge.snapshot().scaleEpoch
        #expect(epochReady > epochBeforeScale)

        // Explicit standalone tare increments scaleEpoch when write succeeds.
        scaleDriver.autoAckWrite = false
        let writesBeforeTare = scaleDriver.recordedWrites().count
        #expect(await bridge.tareScale() == nil)
        #expect(await waitUntilCondition(bridge) { _ in scaleDriver.recordedWrites().count == writesBeforeTare + 1 })
        scaleDriver.completeLastWrite(.succeeded())
        let afterTareSnap = await waitUntil(bridge) { $0.scaleEpoch > epochReady }
        let epochAfterTare = afterTareSnap.scaleEpoch
        #expect(epochAfterTare > epochReady)

        // Confirm standalone tare zero so ExtractionStartGate allows target-weight start.
        clock.advance(by: 100)
        scaleDriver.notify(bytes: bookooWeightFrame(grams: 0.0), endpoint: notifyEndpoint, atMs: clock.now())
        _ = await waitUntil(bridge) { $0.tareStatus == .confirmed }

        // Keep coffee idle fresh and start a 36.00g target-weight extraction.
        clock.advance(by: 50)
        let preStartAt = clock.now()
        box.coffee?.notify(bytes: sampleIdleFrame(brewTempHundredths: 9300), atMs: preStartAt)
        scaleDriver.notify(bytes: bookooWeightFrame(grams: 12.0), endpoint: notifyEndpoint, atMs: preStartAt)
        _ = await waitUntil(bridge) { $0.coffeeAtMs == preStartAt && $0.scaleObservation?.receivedAtMs == preStartAt }

        let profile = CurveProfile(
            id: "factory-v3-001",
            name: "Test Target Shot",
            endMode: "WEIGHT",
            targetHundredthsGram: 3_600,
            parameters: params,
            compensationHundredthsGram: 0,
            scaleMode: true
        )
        let tareWritesBeforePreflight = scaleDriver.recordedWrites().count
        let startErr = await bridge.startExtraction(profile: profile)
        #expect(startErr == nil)

        // Complete preflight tare write, wait for .waitingZero, then emit confirmed near-zero reading (0.10g -> baseline 10).
        #expect(await waitUntilCondition(bridge) { _ in scaleDriver.recordedWrites().count > tareWritesBeforePreflight })
        scaleDriver.completeLastWrite(.succeeded())
        _ = await waitUntil(bridge) { $0.tareStatus == .waitingZero }
        clock.advance(by: 80)
        let zeroAt = clock.now()
        scaleDriver.notify(bytes: bookooWeightFrame(grams: 0.10), endpoint: notifyEndpoint, atMs: zeroAt)
        _ = await waitUntil(bridge) { $0.scaleObservation?.receivedAtMs == zeroAt }

        // Complete 0x02 coffee start write so extractionController transitions to .running with confirmed displayTareBaseline.
        #expect(await waitUntilCondition(bridge) { _ in (box.coffee?.recordedWrites().last?.frame?.bytes.first == 0x02) })
        box.coffee?.completeLastWrite(.succeeded())
        let runningSnap = await waitUntil(bridge) { $0.shotState == .running }
        #expect(runningSnap.shotState == .running)

        // Emit fresh scale reading 18.60g (1860 - 10 = 1850 confirmed net) and 0x80 extraction frame.
        let beforeSeq = runningSnap.latestExtractionSampleSeq
        clock.advance(by: 200)
        scaleDriver.notify(bytes: bookooWeightFrame(grams: 18.60), endpoint: notifyEndpoint, atMs: clock.now())
        clock.advance(by: 20)
        box.coffee?.notify(bytes: sampleExtractionFrame(slotOrPhase: 7, elapsedSeconds: 3, waterTenths: 250, tempHundredths: 9300), atMs: clock.now())
        let sampleSnap = await waitUntil(bridge) { $0.latestExtractionSampleSeq > beforeSeq }
        #expect(sampleSnap.confirmedBeverageHundredthsGram == 1_850)

        let drained = await bridge.drainExtractionSamples(afterSeq: beforeSeq)
        let latestSample = try #require(drained.last)
        #expect(latestSample.scaleReady == true)
        #expect(latestSample.scaleEpoch == epochAfterTare)
        #expect(latestSample.confirmedBeverageHundredthsGram == 1_850)

        // Unexpected mid-shot BLE scale drop increments scaleEpoch and clears confirmedBeverageHundredthsGram.
        let activeScaleGen = scaleDriver.connectGenerations().last ?? 1
        scaleDriver.events.onDisconnected(activeScaleGen, "mid-shot scale drop")
        let disconnectedSnap = await waitUntil(bridge) { $0.scaleState == .disconnected }
        #expect(disconnectedSnap.scaleEpoch > epochAfterTare)
        #expect(disconnectedSnap.confirmedBeverageHundredthsGram == nil)

        try await bridge.shutdown()
    }
}
