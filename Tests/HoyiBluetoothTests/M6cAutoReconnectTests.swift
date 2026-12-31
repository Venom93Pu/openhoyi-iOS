import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class M6cClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 10_000

    func now() -> Int64 { lock.withLock { value } }
    func set(_ next: Int64) { lock.withLock { value = next } }
    func advance(by deltaMs: Int64) { lock.withLock { value += deltaMs } }
}

private final class M6cMockPeripheral: BLEPeripheralBackend, @unchecked Sendable {
    let identifier: UUID
    var canSendWriteWithoutResponse: Bool = true
    var discoveredServiceHandler: (() -> Void)?
    var subscribeHandler: ((GattEndpoint) -> Void)?
    var writeHandler: ((GattEndpoint, Data, GattWriteType) -> Void)?

    init(identifier: UUID) {
        self.identifier = identifier
    }

    func maximumWriteValueLength(for writeType: GattWriteType) -> Int { 185 }
    func discoverServices(_ serviceUUIDs: [String]?) { discoveredServiceHandler?() }
    func discoverCharacteristics(_ characteristicUUIDs: [String]?, for serviceUUID: String) {}
    func setNotifyValue(_ enabled: Bool, serviceUUID: String, characteristicUUID: String) {
        subscribeHandler?(GattEndpoint(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID))
    }
    func writeValue(_ data: Data, serviceUUID: String, characteristicUUID: String, writeType: GattWriteType) {
        writeHandler?(GattEndpoint(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID), data, writeType)
    }
}

/// Fake BLE backend modeling real iOS CoreBluetooth behavior when a coffee machine or scale
/// is powered OFF at app launch (missing from `retrievePeripherals` or never calling `didConnect`)
/// and later powers ON and starts advertising.
private final class M6cColdPowerOnCentralBackend: BLECentralBackend, @unchecked Sendable {
    private let lock = NSLock()
    private weak var _delegate: (any BLECentralBackendDelegate)?
    private var cachedPeripherals: [UUID: M6cMockPeripheral] = [:]
    private var _startScanCount = 0
    private var _stopScanCount = 0
    private var _isScanning = false
    private var _connectCalls: [UUID] = []
    private var _disconnectCalls: [UUID] = []

    var state: BLEAdapterState { .poweredOn }
    var delegate: (any BLECentralBackendDelegate)? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }
    var startScanCount: Int { lock.withLock { _startScanCount } }
    var stopScanCount: Int { lock.withLock { _stopScanCount } }
    var isScanning: Bool { lock.withLock { _isScanning } }
    var connectCalls: [UUID] { lock.withLock { _connectCalls } }
    var disconnectCalls: [UUID] { lock.withLock { _disconnectCalls } }

    func registerCached(_ peripheral: M6cMockPeripheral) {
        lock.withLock { cachedPeripherals[peripheral.identifier] = peripheral }
    }

    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] {
        lock.withLock { identifiers.compactMap { cachedPeripherals[$0] } }
    }

    func startScan(serviceUUIDs: [String]?) {
        lock.withLock {
            _startScanCount += 1
            _isScanning = true
        }
    }

    func stopScan() {
        lock.withLock {
            _stopScanCount += 1
            _isScanning = false
        }
    }

    func connect(_ peripheral: any BLEPeripheralBackend) {
        lock.withLock { _connectCalls.append(peripheral.identifier) }
    }

    func disconnect(peripheralID: UUID) throws {
        lock.withLock { _disconnectCalls.append(peripheralID) }
    }

    func emitAdvertisement(_ adv: BLEAdvertisement, peripheral: M6cMockPeripheral) {
        lock.withLock { cachedPeripherals[peripheral.identifier] = peripheral }
        delegate?.centralBackend(self, didDiscover: adv)
    }

    func emitConnected(_ id: UUID) {
        delegate?.centralBackend(self, didConnect: id)
    }
}

private func m6cHex(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var idx = hex.startIndex
    while idx < hex.endIndex {
        let next = hex.index(idx, offsetBy: 2)
        out.append(UInt8(hex[idx..<next], radix: 16)!)
        idx = next
    }
    return out
}

private final class M6cDriverBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _driver: CoreBluetoothGattDriver?
    var driver: CoreBluetoothGattDriver? {
        get { lock.withLock { _driver } }
        set { lock.withLock { _driver = newValue } }
    }
}

@Suite("M6c Auto-Reconnect: Cold Power-On, Failure Classification & Fallback Scan Hygiene")
struct M6cAutoReconnectTests {
    private func waitUntil(
        _ bridge: LiveRuntimeBridge,
        timeoutIterations: Int = 80,
        predicate: @Sendable (LiveRuntimeSnapshot) -> Bool
    ) async -> LiveRuntimeSnapshot {
        for _ in 0..<timeoutIterations {
            let snap = await bridge.tick()
            if predicate(snap) {
                return snap
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await bridge.tick()
    }

    @Test("openAppWhileCoffeeMachineOffTimesOutWithConnectFailureCleansFallbackScanThenAutoReconnectsOnPowerOn")
    func openAppWhileCoffeeMachineOffTimesOutWithConnectFailureCleansFallbackScanThenAutoReconnectsOnPowerOn() async throws {
        let clock = M6cClock()
        let coffeeID = UUID()
        let backend = M6cColdPowerOnCentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)
        let recoveryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("m6c-coffee-cold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: recoveryDir) }

        let driverBox = M6cDriverBox()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: recoveryDir,
            traceStore: nil,
            allowedStartFrames: [],
            coordinator: coordinator,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = CoreBluetoothGattDriver(
                    role: .coffee,
                    backend: backend,
                    managesCentralScanning: false,
                    clock: { clock.now() },
                    events: events
                )
                driverBox.driver = d
                return d
            }
        )
        defer { Task { try? await bridge.shutdown() } }

        // 1. App opens while coffee machine is powered OFF (not yet advertising / not in retrieve cache).
        var policy = AutoConnectRolePolicy()
        policy.recordAttemptDispatched(nowMs: clock.now())
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")

        let connectingSnap = await bridge.tick()
        #expect(connectingSnap.coffeeState == .connecting)
        #expect(await coordinator.isConnectFallbackScanActive == true)
        #expect(backend.startScanCount == 1)

        // 2. Machine stays OFF past 22s connect timeout -> transitions to `.failed` with `.connect`.
        let connectTimeoutMs = await DeviceSession.connectTimeoutMs
        clock.advance(by: connectTimeoutMs + 100)
        let failedSnap = await waitUntil(bridge) { $0.coffeeState == .failed }
        #expect(failedSnap.coffeeState == .failed)
        #expect(failedSnap.coffeeLastFailure == .connect)

        // Fallback scan MUST stop cleanly once the timed-out attempt enters `.failed`.
        for _ in 0..<40 {
            if await coordinator.isConnectFallbackScanActive == false { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await coordinator.isConnectFallbackScanActive == false)
        #expect(backend.stopScanCount >= 1)

        // 3. Failure policy MUST NOT mark `.connect` as auth failure and schedules crisp 3s retry.
        let decision = CoffeeAutoConnectFailurePolicy.evaluate(
            failure: failedSnap.coffeeLastFailure,
            hasPendingNewPassword: false
        )
        #expect(decision.blocksAutoConnectForAuth == false)
        #expect(decision.retryKind == .connectTimeout)
        policy.recordConnectTimeout(nowMs: clock.now())
        clock.advance(by: AutoConnectRolePolicy.unreachableRetryDelayMs)
        #expect(policy.canAttemptNow(nowMs: clock.now()) == true)

        // 4. Retry attempt starts a FRESH fallback scan; now user turns ON the coffee machine!
        policy.recordAttemptDispatched(nowMs: clock.now())
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "123456")
        #expect(await coordinator.isConnectFallbackScanActive == true)
        #expect(backend.startScanCount == 2)

        let peripheral = M6cMockPeripheral(identifier: coffeeID)
        let driver = try #require(driverBox.driver)
        peripheral.discoveredServiceHandler = {
            guard let gen = driver.currentGeneration else { return }
            driver.handleDidDiscoverServicesAndCharacteristics(
                generation: gen,
                peripheralID: coffeeID,
                services: [
                    DiscoveredGattService(
                        uuid: KnownGatt.coffeeWrite.serviceUUID,
                        characteristics: [
                            DiscoveredGattCharacteristic(
                                uuid: KnownGatt.coffeeWrite.characteristicUUID,
                                write: true,
                                writeWithoutResponse: true,
                                notify: false,
                                indicate: false
                            ),
                            DiscoveredGattCharacteristic(
                                uuid: KnownGatt.coffeeNotify.characteristicUUID,
                                write: false,
                                writeWithoutResponse: false,
                                notify: true,
                                indicate: false
                            ),
                        ]
                    ),
                ]
            )
        }
        peripheral.subscribeHandler = { endpoint in
            guard let gen = driver.currentGeneration else { return }
            driver.handleDidUpdateNotificationState(
                generation: gen,
                peripheralID: coffeeID,
                endpoint: endpoint,
                isNotifying: true
            )
        }
        peripheral.writeHandler = { endpoint, _, _ in
            guard let gen = driver.currentGeneration else { return }
            driver.handleDidWriteValue(generation: gen, peripheralID: coffeeID, endpoint: endpoint)
            // Coffee machine replies with valid FW 1.1.3 0x83 settings frame right after 0x01 auth.
            driver.handleDidUpdateValue(
                generation: gen,
                peripheralID: coffeeID,
                endpoint: KnownGatt.coffeeNotify,
                bytes: m6cHex("8301133d5d0a7d000001db005c")
            )
        }

        // Coffee machine powers on and broadcasts its BLE advertisement.
        backend.emitAdvertisement(
            BLEAdvertisement(
                peripheralID: coffeeID,
                deviceName: "HOYI-001",
                localName: "HOYI-001",
                serviceUUIDs: [KnownGatt.coffeeWrite.serviceUUID],
                rssi: -52
            ),
            peripheral: peripheral
        )
        await coordinator.drainPendingBackendEvents()
        backend.emitConnected(coffeeID)
        await coordinator.drainPendingBackendEvents()

        let readySnap = await waitUntil(bridge) { $0.coffeeState == .ready }
        #expect(readySnap.coffeeState == .ready)
        #expect(readySnap.coffeeLastFailure == nil)
        #expect(readySnap.coffeeAddress == coffeeID.uuidString)
    }

    @Test("genuineCoffeeAuthFailureProjectsAuthInSnapshotSoAutoConnectStops")
    func genuineCoffeeAuthFailureProjectsAuthInSnapshotSoAutoConnectStops() async throws {
        let clock = M6cClock()
        let coffeeID = UUID()
        let backend = M6cColdPowerOnCentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)
        let recoveryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("m6c-coffee-auth-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: recoveryDir) }

        let driverBox = M6cDriverBox()
        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: recoveryDir,
            traceStore: nil,
            allowedStartFrames: [],
            coordinator: coordinator,
            clock: { clock.now() },
            coffeeDriverFactory: { events in
                let d = CoreBluetoothGattDriver(
                    role: .coffee,
                    backend: backend,
                    managesCentralScanning: false,
                    clock: { clock.now() },
                    events: events
                )
                driverBox.driver = d
                return d
            }
        )
        defer { Task { try? await bridge.shutdown() } }

        let peripheral = M6cMockPeripheral(identifier: coffeeID)
        backend.registerCached(peripheral)
        try await bridge.connectCoffee(address: coffeeID.uuidString, password: "000000")
        let driver = try #require(driverBox.driver)

        peripheral.discoveredServiceHandler = {
            guard let gen = driver.currentGeneration else { return }
            driver.handleDidDiscoverServicesAndCharacteristics(
                generation: gen,
                peripheralID: coffeeID,
                services: [
                    DiscoveredGattService(
                        uuid: KnownGatt.coffeeWrite.serviceUUID,
                        characteristics: [
                            DiscoveredGattCharacteristic(
                                uuid: KnownGatt.coffeeWrite.characteristicUUID,
                                write: true,
                                writeWithoutResponse: false,
                                notify: false,
                                indicate: false
                            ),
                            DiscoveredGattCharacteristic(
                                uuid: KnownGatt.coffeeNotify.characteristicUUID,
                                write: false,
                                writeWithoutResponse: false,
                                notify: true,
                                indicate: false
                            ),
                        ]
                    ),
                ]
            )
        }
        peripheral.subscribeHandler = { endpoint in
            guard let gen = driver.currentGeneration else { return }
            driver.handleDidUpdateNotificationState(
                generation: gen,
                peripheralID: coffeeID,
                endpoint: endpoint,
                isNotifying: true
            )
        }
        peripheral.writeHandler = { endpoint, _, _ in
            guard let gen = driver.currentGeneration else { return }
            // Simulate GATT authentication write error while in `.initializing`.
            driver.handleDidWriteValue(
                generation: gen,
                peripheralID: coffeeID,
                endpoint: endpoint,
                errorDescription: "auth rejected"
            )
        }

        backend.emitConnected(coffeeID)
        await coordinator.drainPendingBackendEvents()

        let failedSnap = await waitUntil(bridge) { $0.coffeeState == .failed }
        #expect(failedSnap.coffeeState == .failed)
        #expect(failedSnap.coffeeLastFailure == .auth)
        let decision = CoffeeAutoConnectFailurePolicy.evaluate(
            failure: failedSnap.coffeeLastFailure,
            hasPendingNewPassword: false
        )
        #expect(decision.blocksAutoConnectForAuth == true)
    }

    @Test("scaleFallbackScanCleansUpOnConnectTimeoutAndRestartsOnRetry")
    func scaleFallbackScanCleansUpOnConnectTimeoutAndRestartsOnRetry() async throws {
        let clock = M6cClock()
        let scaleID = UUID()
        let backend = M6cColdPowerOnCentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)
        let recoveryDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("m6c-scale-cold-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: recoveryDir) }

        let bridge = try await LiveRuntimeBridge(
            recoveryDirectory: recoveryDir,
            traceStore: nil,
            allowedStartFrames: [],
            coordinator: coordinator,
            clock: { clock.now() },
            scaleDriverFactory: { adapter, events in
                CoreBluetoothGattDriver(
                    role: .scale,
                    backend: backend,
                    scaleAdapter: adapter,
                    managesCentralScanning: false,
                    clock: { clock.now() },
                    events: events
                )
            }
        )
        defer { Task { try? await bridge.shutdown() } }

        try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
        #expect(await coordinator.isConnectFallbackScanActive == true)
        #expect(backend.startScanCount == 1)

        // Scale stays OFF past connect timeout -> enters `.failed` and MUST stop leaked fallback scan.
        let connectTimeoutMs = await DeviceSession.connectTimeoutMs
        clock.advance(by: connectTimeoutMs + 100)
        let failedSnap = await waitUntil(bridge) { $0.scaleState == .failed }
        #expect(failedSnap.scaleState == .failed)
        for _ in 0..<40 {
            if await coordinator.isConnectFallbackScanActive == false { break }
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await coordinator.isConnectFallbackScanActive == false)
        #expect(backend.stopScanCount >= 1)

        // Subsequent retry starts a fresh fallback scan cleanly.
        try await bridge.connectScale(address: scaleID.uuidString, protocolId: BookooScaleProtocolAdapter.id)
        #expect(await coordinator.isConnectFallbackScanActive == true)
        #expect(backend.startScanCount == 2)
    }
}
