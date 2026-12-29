import CoreBluetooth
import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession
import Testing
@testable import HoyiBluetooth

private final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []

    func append(_ entry: String) {
        lock.withLock { entries.append(entry) }
    }

    var snapshot: [String] {
        lock.withLock { entries }
    }
}

private final class MockPeripheralBackend: BLEPeripheralBackend, @unchecked Sendable {
    let identifier: UUID
    private let lock = NSLock()
    private var _canSendWithoutResponse: Bool
    private var _maxWriteLengths: [GattWriteType: Int]
    private var _discoverServicesCalls: [[String]?] = []
    private var _discoverCharacteristicsCalls: [String] = []
    private var _subscribeCalls: [(enabled: Bool, service: String, characteristic: String)] = []
    private var _writeCalls: [(data: Data, service: String, characteristic: String, writeType: GattWriteType)] = []

    init(
        identifier: UUID = UUID(),
        canSendWithoutResponse: Bool = true,
        maxWriteLengthWithResponse: Int = 185,
        maxWriteLengthWithoutResponse: Int = 20
    ) {
        self.identifier = identifier
        self._canSendWithoutResponse = canSendWithoutResponse
        self._maxWriteLengths = [
            .withResponse: maxWriteLengthWithResponse,
            .withoutResponse: maxWriteLengthWithoutResponse,
        ]
    }

    var canSendWriteWithoutResponse: Bool {
        lock.withLock { _canSendWithoutResponse }
    }

    func setCanSendWithoutResponse(_ value: Bool) {
        lock.withLock { _canSendWithoutResponse = value }
    }

    func maximumWriteValueLength(for writeType: GattWriteType) -> Int {
        lock.withLock { _maxWriteLengths[writeType] ?? 20 }
    }

    func discoverServices(_ serviceUUIDs: [String]?) {
        lock.withLock { _discoverServicesCalls.append(serviceUUIDs) }
    }

    func discoverCharacteristics(_ characteristicUUIDs: [String]?, for serviceUUID: String) {
        lock.withLock { _discoverCharacteristicsCalls.append(serviceUUID) }
    }

    func setNotifyValue(_ enabled: Bool, serviceUUID: String, characteristicUUID: String) {
        lock.withLock { _subscribeCalls.append((enabled, serviceUUID, characteristicUUID)) }
    }

    func writeValue(_ data: Data, serviceUUID: String, characteristicUUID: String, writeType: GattWriteType) {
        lock.withLock { _writeCalls.append((data, serviceUUID, characteristicUUID, writeType)) }
    }

    var discoverServicesCallCount: Int { lock.withLock { _discoverServicesCalls.count } }
    var discoverCharacteristicsCalls: [String] { lock.withLock { _discoverCharacteristicsCalls } }
    var subscribeCalls: [(enabled: Bool, service: String, characteristic: String)] {
        lock.withLock { _subscribeCalls }
    }
    var writeCalls: [(data: Data, service: String, characteristic: String, writeType: GattWriteType)] {
        lock.withLock { _writeCalls }
    }
}

private final class MockBLECentralBackend: BLECentralBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var _state: BLEAdapterState
    private weak var _delegate: (any BLECentralBackendDelegate)?
    private var _peripherals: [UUID: MockPeripheralBackend] = [:]
    private var _connectAttempted: Set<UUID> = []
    private var _disconnectTracker = PeripheralDisconnectTracker()
    private var _startScanCount = 0
    private var _stopScanCount = 0
    private var _connectCalls: [UUID] = []
    private var _disconnectCalls: [UUID] = []
    private var _disconnectErrors: [UUID: any Error] = [:]
    private let eventLog: EventLog?

    init(state: BLEAdapterState = .poweredOn, eventLog: EventLog? = nil) {
        self._state = state
        self.eventLog = eventLog
    }

    var state: BLEAdapterState {
        lock.withLock { _state }
    }

    var delegate: (any BLECentralBackendDelegate)? {
        get { lock.withLock { _delegate } }
        set { lock.withLock { _delegate = newValue } }
    }

    func register(_ peripheral: MockPeripheralBackend) {
        lock.withLock { _peripherals[peripheral.identifier] = peripheral }
    }

    func failDisconnect(for id: UUID, with error: any Error) {
        lock.withLock { _disconnectErrors[id] = error }
    }

    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] {
        lock.withLock { identifiers.compactMap { _peripherals[$0] } }
    }

    func startScan(serviceUUIDs: [String]?) {
        lock.withLock { _startScanCount += 1 }
        eventLog?.append("backend.startScan")
    }

    func stopScan() {
        lock.withLock { _stopScanCount += 1 }
        eventLog?.append("backend.stopScan")
    }

    func connect(_ peripheral: any BLEPeripheralBackend) {
        lock.withLock {
            _connectCalls.append(peripheral.identifier)
            _connectAttempted.insert(peripheral.identifier)
            _disconnectTracker.recordConnectAttempt(for: peripheral.identifier)
        }
        eventLog?.append("backend.connect:\(peripheral.identifier.uuidString)")
    }

    func disconnect(peripheralID: UUID) throws {
        let injectedError = lock.withLock { () -> (any Error)? in
            _disconnectCalls.append(peripheralID)
            if _connectAttempted.remove(peripheralID) != nil {
                _disconnectTracker.recordLocalDisconnect(for: peripheralID)
            }
            return _disconnectErrors[peripheralID]
        }
        eventLog?.append("backend.disconnect:\(peripheralID.uuidString)")
        if let injectedError {
            throw injectedError
        }
    }

    var startScanCount: Int { lock.withLock { _startScanCount } }
    var stopScanCount: Int { lock.withLock { _stopScanCount } }
    var connectCalls: [UUID] { lock.withLock { _connectCalls } }
    var disconnectCalls: [UUID] { lock.withLock { _disconnectCalls } }

    func emitDiscover(_ advertisement: BLEAdvertisement) {
        delegate?.centralBackend(self, didDiscover: advertisement)
    }

    func emitState(_ state: BLEAdapterState) {
        lock.withLock { _state = state }
        delegate?.centralBackend(self, didUpdateState: state)
    }

    func emitConnect(_ id: UUID) {
        lock.withLock {
            _connectAttempted.insert(id)
            _disconnectTracker.recordDidConnect(for: id)
        }
        delegate?.centralBackend(self, didConnect: id)
    }

    func emitFailToConnect(_ id: UUID, reason: String = "connect failed") {
        lock.withLock {
            _connectAttempted.remove(id)
            _ = _disconnectTracker.recordDidFailToConnect(for: id)
        }
        delegate?.centralBackend(self, didFailToConnect: id, reason: reason)
    }

    func emitDisconnect(_ id: UUID, reason: String = "remote disconnect") {
        let decision = lock.withLock { () -> PeripheralDisconnectTracker.DisconnectDecision in
            let decision = _disconnectTracker.handleDidDisconnect(for: id)
            if decision.shouldRemoveRetained {
                _connectAttempted.remove(id)
            }
            return decision
        }
        guard decision.shouldForward else { return }
        delegate?.centralBackend(self, didDisconnect: id, reason: reason)
    }
}

private struct TestCloseError: Error, Equatable {}

private final class SpyTransportDriver: GattTransportDriver, @unchecked Sendable {
    let label: String
    private let log: EventLog
    private let lock = NSLock()
    var closeError: (any Error)?
    private var _connectedGenerations: [UInt64] = []
    private var _disconnectedGenerations: [UInt64] = []
    private var _closedGenerations: [UInt64] = []

    init(label: String, log: EventLog, closeError: (any Error)? = nil) {
        self.label = label
        self.log = log
        self.closeError = closeError
    }

    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        lock.withLock { _connectedGenerations.append(generation) }
        log.append("\(label).connect:g\(generation):\(address)")
        return .accepted
    }

    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        .accepted
    }

    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        .accepted
    }

    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission {
        .accepted
    }

    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission {
        .accepted
    }

    func disconnect(generation: UInt64) {
        lock.withLock { _disconnectedGenerations.append(generation) }
        log.append("\(label).disconnect:g\(generation)")
    }

    func close(generation: UInt64) throws {
        let error = lock.withLock { () -> (any Error)? in
            _closedGenerations.append(generation)
            return closeError
        }
        log.append("\(label).close:g\(generation)")
        if let error { throw error }
    }

    var connectedGenerations: [UInt64] { lock.withLock { _connectedGenerations } }
    var closedGenerations: [UInt64] { lock.withLock { _closedGenerations } }
}

private final class CompletionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _results: [(generation: UInt64, token: UInt64, result: GattOperationResult)] = []
    private var _disconnects: [(generation: UInt64, reason: String)] = []
    private var _notifications: [(generation: UInt64, endpoint: GattEndpoint, bytes: [UInt8])] = []

    func makeEvents() -> CoreBluetoothGattEvents {
        CoreBluetoothGattEvents(
            onComplete: { [weak self] gen, token, result in
                self?.lock.withLock { self?._results.append((gen, token, result)) }
            },
            onDisconnected: { [weak self] gen, reason in
                self?.lock.withLock { self?._disconnects.append((gen, reason)) }
            },
            onNotification: { [weak self] gen, endpoint, bytes, _ in
                self?.lock.withLock { self?._notifications.append((gen, endpoint, bytes)) }
            }
        )
    }

    var results: [(generation: UInt64, token: UInt64, result: GattOperationResult)] {
        lock.withLock { _results }
    }
    var disconnects: [(generation: UInt64, reason: String)] {
        lock.withLock { _disconnects }
    }
    var notifications: [(generation: UInt64, endpoint: GattEndpoint, bytes: [UInt8])] {
        lock.withLock { _notifications }
    }
}

private final class LockedList<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []

    func append(_ item: T) {
        lock.withLock { items.append(item) }
    }

    var snapshot: [T] {
        lock.withLock { items }
    }
}

private final class SpyFactoryQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [SpyTransportDriver]
    private let log: EventLog

    init(_ items: [SpyTransportDriver], log: EventLog) {
        self.items = items
        self.log = log
    }

    func nextScale() -> SpyTransportDriver {
        lock.withLock { items.removeFirst() }
    }

    func makeCoffee() -> SpyTransportDriver {
        SpyTransportDriver(label: "coffee", log: log)
    }
}

@Suite("CentralCoordinatorTests")
struct CentralCoordinatorTests {
    private let coffeeID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let otherCoffeeID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let scale1ID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!
    private let scale2ID = UUID(uuidString: "44444444-4444-4444-4444-444444444444")!

    @Test
    func scanBlockedDuringUnsettledExtraction() async throws {
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)

        for state in [ExtractionState.starting, .running, .stopRequested, .outcomeUnknown] {
            await coordinator.updateExtractionState(state, coffeeAddress: coffeeID.uuidString)

            await #expect(throws: BluetoothCoordinatorError.extractionInProgress(state)) {
                try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
            }
            await #expect(throws: BluetoothCoordinatorError.extractionInProgress(state)) {
                try await coordinator.connectScale(
                    address: scale1ID.uuidString,
                    protocolId: BookooScaleProtocolAdapter.id,
                    generation: 1,
                    token: 1
                )
            }
            await #expect(throws: BluetoothCoordinatorError.extractionInProgress(state)) {
                try await coordinator.connectCoffee(
                    address: otherCoffeeID.uuidString,
                    generation: 1,
                    token: 1
                )
            }
        }
        #expect(backend.startScanCount == 0)
        #expect(backend.connectCalls.isEmpty)

        // Recovery reconnect to the SAME coffee machine is allowed during `.outcomeUnknown`.
        await coordinator.updateExtractionState(.outcomeUnknown, coffeeAddress: coffeeID.uuidString)
        let sameCoffeePeripheral = MockPeripheralBackend(identifier: coffeeID)
        backend.register(sameCoffeePeripheral)
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 2, token: 1)
        #expect(backend.connectCalls == [coffeeID])

        // Once settled, scanning resumes.
        await coordinator.updateExtractionState(.idle, coffeeAddress: nil)
        try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        #expect(backend.startScanCount == 1)
    }

    @Test
    func singleSlotClosesOldOwnerBeforeConnectingNew() async throws {
        let log = EventLog()
        let backend = MockBLECentralBackend(eventLog: log)
        let driver1 = SpyTransportDriver(label: "scale1", log: log)
        let driver2 = SpyTransportDriver(label: "scale2", log: log)
        let driver3 = SpyTransportDriver(label: "scale3", log: log)
        let queue = SpyFactoryQueue([driver1, driver2, driver3], log: log)

        let coordinator = CentralManagerCoordinator(
            backend: backend,
            driverFactory: { role, _, _, _ in
                role == .scale ? queue.nextScale() : queue.makeCoffee()
            }
        )

        try await coordinator.connectScale(
            address: scale1ID.uuidString,
            protocolId: BookooScaleProtocolAdapter.id,
            generation: 1,
            token: 1
        )
        try await coordinator.connectScale(
            address: scale2ID.uuidString,
            protocolId: FelicitaScaleProtocolAdapter.id,
            generation: 2,
            token: 1
        )

        let events = log.snapshot
        let oldCloseIndex = try #require(events.firstIndex(of: "scale1.close:g1"))
        let newConnectIndex = try #require(events.firstIndex(of: "scale2.connect:g2:\(scale2ID.uuidString)"))
        #expect(oldCloseIndex < newConnectIndex)
        #expect(await coordinator.scaleSlotBlocked == false)

        // If closing the active scale throws, slot permanently enters `.blocked` and refuses replacement.
        driver2.closeError = TestCloseError()
        await #expect(throws: BluetoothCoordinatorError.self) {
            try await coordinator.connectScale(
                address: scale1ID.uuidString,
                protocolId: BookooScaleProtocolAdapter.id,
                generation: 3,
                token: 1
            )
        }
        #expect(await coordinator.scaleSlotBlocked == true)
        #expect(driver3.connectedGenerations.isEmpty)

        await #expect(throws: BluetoothCoordinatorError.scaleSlotBlocked) {
            try await coordinator.connectScale(
                address: scale1ID.uuidString,
                protocolId: BookooScaleProtocolAdapter.id,
                generation: 4,
                token: 1
            )
        }
    }

    @Test
    func enteringMockModeForceDisconnectsLiveBle() async throws {
        let log = EventLog()
        let backend = MockBLECentralBackend(eventLog: log)
        let coffeeDriver = SpyTransportDriver(label: "coffee", log: log)
        let scaleDriver = SpyTransportDriver(label: "scale", log: log)
        let coordinator = CentralManagerCoordinator(
            backend: backend,
            driverFactory: { role, _, _, _ in
                role == .coffee ? coffeeDriver : scaleDriver
            }
        )

        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        try await coordinator.connectScale(
            address: scale1ID.uuidString,
            protocolId: BookooScaleProtocolAdapter.id,
            generation: 2,
            token: 1
        )
        try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })

        // Even during an unsettled extraction, switching to `.mock` forcibly tears down live BLE.
        await coordinator.updateExtractionState(.running, coffeeAddress: coffeeID.uuidString)
        try await coordinator.setRuntimeMode(.mock)

        #expect(await coordinator.runtimeMode == .mock)
        #expect(coffeeDriver.closedGenerations == [1])
        #expect(scaleDriver.closedGenerations == [2])
        #expect(backend.stopScanCount >= 1)

        // All subsequent live BLE calls must be rejected while in `.mock`.
        await coordinator.updateExtractionState(.idle, coffeeAddress: nil)
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        }
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.acquireExternalScanLease(owner: .printer)
        }
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 3, token: 1)
        }
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.connectScale(
                address: scale1ID.uuidString,
                protocolId: BookooScaleProtocolAdapter.id,
                generation: 4,
                token: 1
            )
        }
    }

    @Test
    func strictUuidUniquenessRejectsDuplicateServices() throws {
        let backend = MockBLECentralBackend()
        let peripheral = MockPeripheralBackend(identifier: scale1ID)
        backend.register(peripheral)
        let box = CompletionBox()
        let driver = CoreBluetoothGattDriver(
            role: .scale,
            backend: backend,
            scaleAdapter: FelicitaScaleProtocolAdapter,
            events: box.makeEvents()
        )

        #expect(try driver.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
        driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
        #expect(try driver.discover(generation: 1, token: 2) == .accepted)

        // Duplicate service UUID expressed with both 16-bit SIG form and canonical 128-bit form.
        let duplicateServices = [
            DiscoveredGattService(
                uuid: "FFE0",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "FFE1", write: true, writeWithoutResponse: true, notify: true)
                ]
            ),
            DiscoveredGattService(
                uuid: "0000ffe0-0000-1000-8000-00805f9b34fb",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "0000ffe1-0000-1000-8000-00805f9b34fb", write: true, writeWithoutResponse: true, notify: true)
                ]
            ),
        ]
        driver.handleDidDiscoverServicesAndCharacteristics(generation: 1, peripheralID: scale1ID, services: duplicateServices)

        let discoverResult = try #require(box.results.last)
        #expect(discoverResult.generation == 1)
        #expect(discoverResult.token == 2)
        if case .failed(let reason) = discoverResult.result {
            #expect(reason.lowercased().contains("duplicate"))
        } else {
            Issue.record("Expected .failed for duplicate services, got \(discoverResult.result)")
        }

        // Lookup helper must also reject duplicate matching services instead of picking first.
        let resolved = CoreBluetoothGattDriver.resolveUniqueCharacteristic(
            endpoint: GattEndpoint(serviceUUID: "FFE0", characteristicUUID: "FFE1"),
            in: duplicateServices
        )
        #expect(resolved == nil)
    }

    @Test
    func shortSigUuidCanonicalizedForAcaiaBinding() throws {
        let services = [
            DiscoveredGattService(
                uuid: "1820",
                characteristics: [
                    DiscoveredGattCharacteristic(uuid: "2A80", write: true, writeWithoutResponse: true, notify: true)
                ]
            )
        ]
        let flattened = try CoreBluetoothGattDriver.validateAndFlatten(
            services: services,
            targetServiceUUIDs: CoreBluetoothGattDriver.targetServiceUUIDs(
                for: .scale,
                scaleAdapter: AcaiaLegacyScaleProtocolAdapter
            ),
            role: .scale,
            scaleAdapter: AcaiaLegacyScaleProtocolAdapter
        ).get()

        #expect(flattened.count == 1)
        #expect(flattened[0].endpoint.serviceUUID == "00001820-0000-1000-8000-00805f9b34fb")
        #expect(flattened[0].endpoint.characteristicUUID == "00002a80-0000-1000-8000-00805f9b34fb")
        #expect(AcaiaGattBinding.resolve(flattened.map(\.asScaleCharacteristicInfo))?.id == AcaiaLegacyScaleProtocolAdapter.id)
    }

    @Test
    func staleGenerationCallbacksDroppedAndLegacyMacRejected() throws {
        let backend = MockBLECentralBackend()
        let peripheral = MockPeripheralBackend(identifier: scale1ID)
        backend.register(peripheral)
        let box = CompletionBox()
        let driver = CoreBluetoothGattDriver(
            role: .scale,
            backend: backend,
            scaleAdapter: BookooScaleProtocolAdapter,
            events: box.makeEvents()
        )

        // CoreBluetooth cannot connect to legacy Android MAC addresses.
        let macResult = try driver.connect(generation: 1, token: 1, address: "AA:BB:CC:DD:EE:FF")
        if case .rejected = macResult {
            // expected
        } else {
            Issue.record("Expected .rejected for legacy MAC, got \(macResult)")
        }

        #expect(try driver.connect(generation: 2, token: 10, address: scale1ID.uuidString) == .accepted)
        // Stale generation callbacks must be ignored completely.
        driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
        driver.handleDidDisconnect(generation: 1, peripheralID: scale1ID, reason: "stale drop")
        #expect(box.results.isEmpty)
        #expect(box.disconnects.isEmpty)

        // Current generation connect succeeds.
        driver.handleDidConnect(generation: 2, peripheralID: scale1ID)
        #expect(box.results.count == 1)
        #expect(box.results[0].generation == 2)
        #expect(box.results[0].result == .succeeded(characteristics: []))
    }

    @Test
    func writeRespectsProtocolModeAndMaxWriteValueLength() throws {
        let backend = MockBLECentralBackend()
        let peripheral = MockPeripheralBackend(
            identifier: scale1ID,
            canSendWithoutResponse: false,
            maxWriteLengthWithResponse: 20,
            maxWriteLengthWithoutResponse: 12
        )
        backend.register(peripheral)
        let box = CompletionBox()
        let driver = CoreBluetoothGattDriver(
            role: .scale,
            backend: backend,
            scaleAdapter: BookooScaleProtocolAdapter,
            events: box.makeEvents()
        )

        #expect(try driver.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
        driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
        #expect(try driver.discover(generation: 1, token: 2) == .accepted)
        driver.handleDidDiscoverServicesAndCharacteristics(
            generation: 1,
            peripheralID: scale1ID,
            services: [
                DiscoveredGattService(
                    uuid: "0FFE",
                    characteristics: [
                        DiscoveredGattCharacteristic(uuid: "FF12", write: true, writeWithoutResponse: true),
                        DiscoveredGattCharacteristic(uuid: "FF11", notify: true),
                    ]
                )
            ]
        )

        // Oversized payload rejected before dispatch based on maximumWriteValueLength(for:).
        let oversized = ByteFrame(Array(repeating: 0x03, count: 21))
        let oversizedSubmission = try driver.write(
            generation: 1,
            token: 3,
            endpoint: KnownGatt.bookooWrite,
            frame: oversized,
            withResponse: true
        )
        if case .rejected = oversizedSubmission { } else {
            Issue.record("Expected oversized write rejection, got \(oversizedSubmission)")
        }

        // I3: Write without response defers under backpressure (never silently drops) until peripheralIsReady fires.
        let small = ByteFrame([0x03, 0x0B, 0x01, 0x00, 0x00, 0x08])
        let writesBeforeDefer = peripheral.writeCalls.count
        #expect(try driver.write(
            generation: 1,
            token: 4,
            endpoint: KnownGatt.bookooWrite,
            frame: small,
            withResponse: false
        ) == .accepted)
        #expect(peripheral.writeCalls.count == writesBeforeDefer)
        #expect(!box.results.contains { $0.token == 4 })

        // Concurrent write while deferred write holds serial pending slot is rejected.
        let concurrentWhileDeferred = try driver.write(
            generation: 1,
            token: 40,
            endpoint: KnownGatt.bookooWrite,
            frame: small,
            withResponse: false
        )
        if case .rejected = concurrentWhileDeferred { } else {
            Issue.record("Expected concurrent write rejection while deferred, got \(concurrentWhileDeferred)")
        }

        // Once peripheral signals ready, the deferred write dispatches with .withoutResponse and completes token 4.
        peripheral.setCanSendWithoutResponse(true)
        driver.handleIsReadyToSendWriteWithoutResponse(generation: 1, peripheralID: scale1ID)
        driver.flushCallbacks()
        #expect(peripheral.writeCalls.count == writesBeforeDefer + 1)
        #expect(peripheral.writeCalls.last?.writeType == .withoutResponse)
        #expect(box.results.contains { $0.token == 4 && $0.result == .succeeded(characteristics: []) })

        // When already ready, writeWithoutResponse sends immediately with .withoutResponse and completes asynchronously.
        #expect(try driver.write(
            generation: 1,
            token: 5,
            endpoint: KnownGatt.bookooWrite,
            frame: small,
            withResponse: false
        ) == .accepted)
        driver.flushCallbacks()
        #expect(peripheral.writeCalls.last?.writeType == .withoutResponse)
        #expect(box.results.contains { $0.token == 5 && $0.result == .succeeded(characteristics: []) })

        // Failed .withResponse write callback becomes .unknown, never .failed.
        #expect(try driver.write(
            generation: 1,
            token: 6,
            endpoint: KnownGatt.bookooWrite,
            frame: small,
            withResponse: true
        ) == .accepted)
        #expect(peripheral.writeCalls.last?.writeType == .withResponse)
        driver.handleDidWriteValue(
            generation: 1,
            peripheralID: scale1ID,
            endpoint: KnownGatt.bookooWrite,
            errorDescription: "ATT error"
        )
        let writeOutcome = try #require(box.results.last { $0.token == 6 })
        if case .unknown = writeOutcome.result { } else {
            Issue.record("Expected .unknown for failed write callback, got \(writeOutcome.result)")
        }
    }

    @Test
    func scanLeaseArbitrationAndTimemoreManufacturerClassification() async throws {
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)

        let discovered = LockedList<DiscoveredBluetoothDevice>()
        try await coordinator.startScan(
            owner: .automatic,
            durationMs: 5_000,
            onDevice: { discovered.append($0) },
            onFinished: { _ in }
        )

        // Timemore 2025 broadcast: service FFF0 + manufacturer data [0x01, 0x03] => Timemore ESP.
        backend.emitDiscover(
            BLEAdvertisement(
                peripheralID: scale1ID,
                deviceName: nil,
                localName: "TIMEMORE",
                serviceUUIDs: ["FFF0"],
                timemoreManufacturerData: [0x01, 0x03],
                rssi: -52
            )
        )
        // Wait briefly for FIFO event bridge into coordinator actor.
        await coordinator.drainPendingBackendEvents()
        let items = discovered.snapshot
        #expect(items.count == 1)
        #expect(items[0].candidateRole == .scale)
        #expect(items[0].scaleProtocolId == TimemoreEspScaleProtocolAdapter.id)

        // Printer lease preempts automatic scan and blocks automatic scans until released.
        #expect(try await coordinator.acquireExternalScanLease(owner: .printer) == true)
        await #expect(throws: BluetoothCoordinatorError.scanAlreadyRunning(.printer)) {
            try await coordinator.startScan(owner: .automatic, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        }
        await coordinator.releaseExternalScanLease(owner: .printer)
        try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        #expect(backend.startScanCount == 2)
    }

    @Test
    func connectFallbackScanStoppedWhenEnteringMockMode() async throws {
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)

        // Peripheral not cached in retrievePeripherals => starts live connect-fallback scan.
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        #expect(backend.startScanCount == 1)

        try await coordinator.setRuntimeMode(.mock)
        #expect(backend.stopScanCount == 1)
    }

    @Test
    func sameUuidReconnectSuppressesDelayedDisconnectAndPreservesRetention() async throws {
        // Unit check on backend disconnect-epoch tracker.
        var tracker = PeripheralDisconnectTracker()
        tracker.recordConnectAttempt(for: coffeeID)
        tracker.recordLocalDisconnect(for: coffeeID)
        // Case A: no reconnect -> real teardown and forward.
        let standalone = tracker.handleDidDisconnect(for: coffeeID)
        #expect(standalone.shouldRemoveRetained == true)
        #expect(standalone.shouldForward == true)

        // Case B: local disconnect + immediate reconnect -> late disconnect suppressed and retained kept.
        tracker.recordConnectAttempt(for: coffeeID)
        tracker.recordLocalDisconnect(for: coffeeID)
        tracker.recordConnectAttempt(for: coffeeID)
        let stale = tracker.handleDidDisconnect(for: coffeeID)
        #expect(stale.shouldRemoveRetained == false)
        #expect(stale.shouldForward == false)

        // Case C: coalesced cancel skipped stale disconnect -> didConnect clears suppression so later drop forwards.
        tracker.recordLocalDisconnect(for: coffeeID)
        tracker.recordConnectAttempt(for: coffeeID)
        tracker.recordDidConnect(for: coffeeID)
        let realDrop = tracker.handleDidDisconnect(for: coffeeID)
        #expect(realDrop.shouldRemoveRetained == true)
        #expect(realDrop.shouldForward == true)

        // End-to-end check on CentralManagerCoordinator with real CoreBluetoothGattDriver.
        let backend = MockBLECentralBackend()
        let peripheral = MockPeripheralBackend(identifier: coffeeID)
        backend.register(peripheral)
        let box = CompletionBox()
        let coordinator = CentralManagerCoordinator(backend: backend, coffeeEvents: box.makeEvents())

        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        // Immediate same-UUID reconnect (e.g., .outcomeUnknown recovery) closes g1 and opens g2.
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 2, token: 2)

        // Late g1 disconnect arrives before g2 finishes connecting: must NOT kill g2.
        backend.emitDisconnect(coffeeID, reason: "stale g1 disconnect")
        await coordinator.drainPendingBackendEvents()
        #expect(box.disconnects.isEmpty)

        // g2 connects; subsequent disconnect belongs to g2 and MUST be forwarded.
        backend.emitConnect(coffeeID)
        await coordinator.drainPendingBackendEvents()
        #expect(box.results.contains { $0.generation == 2 && $0.token == 2 && $0.result == .succeeded(characteristics: []) })

        backend.emitDisconnect(coffeeID, reason: "genuine g2 drop")
        await coordinator.drainPendingBackendEvents()
        #expect(box.disconnects.count == 1)
        #expect(box.disconnects[0].generation == 2)
    }

    @Test
    func extractTimemoreManufacturerDataParsesLittleEndianFFFFPayload() {
        let validAdv: [String: Any] = [
            CBAdvertisementDataManufacturerDataKey: Data([0xFF, 0xFF, 0x01, 0x03])
        ]
        let payload = BLEAdvertisement.extractTimemoreManufacturerData(from: validAdv)
        #expect(payload == [0x01, 0x03])
        #expect(
            ScaleAdvertisementClassifier.protocolId(
                name: "TIMEMORE",
                serviceUUIDs: ["FFF0"],
                timemoreManufacturerData: payload
            ) == TimemoreEspScaleProtocolAdapter.id
        )

        let appleAdv: [String: Any] = [
            CBAdvertisementDataManufacturerDataKey: Data([0x4C, 0x00, 0x01, 0x03])
        ]
        #expect(BLEAdvertisement.extractTimemoreManufacturerData(from: appleAdv) == nil)

        let shortAdv: [String: Any] = [
            CBAdvertisementDataManufacturerDataKey: Data([0xFF])
        ]
        #expect(BLEAdvertisement.extractTimemoreManufacturerData(from: shortAdv) == nil)
    }

    @Test
    func duplicateCharacteristicsAndAmbiguousAcaiaDiFluidBindingsFailDiscovery() throws {
        // 1. Duplicate characteristic UUID inside a single matching service.
        do {
            let backend = MockBLECentralBackend()
            backend.register(MockPeripheralBackend(identifier: scale1ID))
            let box = CompletionBox()
            let driver = CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: FelicitaScaleProtocolAdapter,
                events: box.makeEvents()
            )
            #expect(try driver.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
            driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
            #expect(try driver.discover(generation: 1, token: 2) == .accepted)
            driver.handleDidDiscoverServicesAndCharacteristics(
                generation: 1,
                peripheralID: scale1ID,
                services: [
                    DiscoveredGattService(
                        uuid: "FFE0",
                        characteristics: [
                            DiscoveredGattCharacteristic(uuid: "FFE1", write: true, notify: true),
                            DiscoveredGattCharacteristic(uuid: "0000ffe1-0000-1000-8000-00805f9b34fb", write: true, notify: true),
                        ]
                    )
                ]
            )
            let result = try #require(box.results.last)
            if case .failed(let reason) = result.result {
                #expect(reason.lowercased().contains("duplicate"))
            } else {
                Issue.record("Expected .failed for duplicate characteristics, got \(result.result)")
            }
        }

        // 2. Ambiguous Acaia (both legacy 1820/2A80 and AP 49535343 present).
        do {
            let backend = MockBLECentralBackend()
            backend.register(MockPeripheralBackend(identifier: scale1ID))
            let box = CompletionBox()
            let driver = CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: AcaiaLegacyScaleProtocolAdapter,
                events: box.makeEvents()
            )
            #expect(try driver.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
            driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
            #expect(try driver.discover(generation: 1, token: 2) == .accepted)
            driver.handleDidDiscoverServicesAndCharacteristics(
                generation: 1,
                peripheralID: scale1ID,
                services: [
                    DiscoveredGattService(
                        uuid: "1820",
                        characteristics: [
                            DiscoveredGattCharacteristic(uuid: "2A80", write: true, notify: true)
                        ]
                    ),
                    DiscoveredGattService(
                        uuid: "49535343-fe7d-4ae5-8fa9-9fafd205e455",
                        characteristics: [
                            DiscoveredGattCharacteristic(uuid: "49535343-8841-43f4-a8d4-ecbe34729bb3", write: true),
                            DiscoveredGattCharacteristic(uuid: "49535343-1e4d-4bd9-ba61-23c647249616", notify: true),
                        ]
                    ),
                ]
            )
            let result = try #require(box.results.last)
            if case .failed(let reason) = result.result {
                #expect(reason.lowercased().contains("ambiguous"))
            } else {
                Issue.record("Expected .failed for ambiguous Acaia binding, got \(result.result)")
            }
        }

        // 3. Ambiguous DiFluid (both 00EE and 00DD present).
        do {
            let backend = MockBLECentralBackend()
            backend.register(MockPeripheralBackend(identifier: scale1ID))
            let box = CompletionBox()
            let driver = CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: DiFluidScaleProtocolAdapter,
                events: box.makeEvents()
            )
            #expect(try driver.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
            driver.handleDidConnect(generation: 1, peripheralID: scale1ID)
            #expect(try driver.discover(generation: 1, token: 2) == .accepted)
            driver.handleDidDiscoverServicesAndCharacteristics(
                generation: 1,
                peripheralID: scale1ID,
                services: [
                    DiscoveredGattService(
                        uuid: "00EE",
                        characteristics: [
                            DiscoveredGattCharacteristic(uuid: "AA01", notify: true),
                            DiscoveredGattCharacteristic(uuid: "AA02", write: true),
                        ]
                    ),
                    DiscoveredGattService(
                        uuid: "00DD",
                        characteristics: [
                            DiscoveredGattCharacteristic(uuid: "AA01", notify: true),
                            DiscoveredGattCharacteristic(uuid: "AA02", write: true),
                        ]
                    ),
                ]
            )
            let result = try #require(box.results.last)
            if case .failed(let reason) = result.result {
                #expect(reason.lowercased().contains("ambiguous"))
            } else {
                Issue.record("Expected .failed for ambiguous DiFluid binding, got \(result.result)")
            }
        }
    }

    @Test
    func connectFallbackScanSurvivesManualEndPrinterReleaseAndDisconnectGates() async throws {
        // 1. Manual scan cancelled while connect-fallback waiter exists must keep scanning until matched.
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)

        try await coordinator.startScan(owner: .manual, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        #expect(backend.startScanCount == 1)

        // Uncached peripheral waits on scan.
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        await coordinator.cancelScan(owner: .manual)
        #expect(backend.stopScanCount == 0)

        // Advertisement arrives -> registers peripheral, connects, and stops fallback scan.
        let discoveredPeripheral = MockPeripheralBackend(identifier: coffeeID)
        backend.register(discoveredPeripheral)
        backend.emitDiscover(BLEAdvertisement(peripheralID: coffeeID, deviceName: "HOYI", localName: "HOYI", rssi: -45))
        await coordinator.drainPendingBackendEvents()
        #expect(backend.connectCalls == [coffeeID])
        #expect(backend.stopScanCount == 1)

        // 2. Printer lease blocks fallback scan; releasing lease starts fallback scan for waiting scale.
        #expect(try await coordinator.acquireExternalScanLease(owner: .printer) == true)
        try await coordinator.connectScale(
            address: scale1ID.uuidString,
            protocolId: BookooScaleProtocolAdapter.id,
            generation: 2,
            token: 1
        )
        #expect(backend.startScanCount == 1)
        await coordinator.releaseExternalScanLease(owner: .printer)
        #expect(backend.startScanCount == 2)

        // 3. Bluetooth power-off resets connect-fallback scan state and stops scan.
        backend.emitState(.poweredOff)
        await coordinator.drainPendingBackendEvents()
        #expect(backend.stopScanCount == 2)

        // 4. disconnectCoffee / disconnectScale respect unsettled extraction and mock mode.
        await coordinator.updateExtractionState(.running, coffeeAddress: coffeeID.uuidString)
        await #expect(throws: BluetoothCoordinatorError.extractionInProgress(.running)) {
            try await coordinator.disconnectCoffee()
        }
        await #expect(throws: BluetoothCoordinatorError.extractionInProgress(.running)) {
            try await coordinator.disconnectScale()
        }
        try await coordinator.setRuntimeMode(.mock)
        await coordinator.updateExtractionState(.idle, coffeeAddress: nil)
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.disconnectCoffee()
        }
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.disconnectScale()
        }

        // 5. disconnectScale routes through SingleScaleSlot.closeCurrent() and blocks slot on close throw.
        let log = EventLog()
        let scaleBackend = MockBLECentralBackend(eventLog: log)
        let failingScale = SpyTransportDriver(label: "scale", log: log, closeError: TestCloseError())
        let scaleCoordinator = CentralManagerCoordinator(
            backend: scaleBackend,
            driverFactory: { _, _, _, _ in failingScale }
        )
        try await scaleCoordinator.connectScale(
            address: scale1ID.uuidString,
            protocolId: BookooScaleProtocolAdapter.id,
            generation: 1,
            token: 1
        )
        await #expect(throws: BluetoothCoordinatorError.self) {
            try await scaleCoordinator.disconnectScale()
        }
        #expect(await scaleCoordinator.scaleSlotBlocked == true)
    }

    @Test
    func remoteDisconnectReconnectNeverSwallowsSubsequentRealDisconnect() async throws {
        let backend = MockBLECentralBackend()
        backend.register(MockPeripheralBackend(identifier: coffeeID))
        let box = CompletionBox()
        let coordinator = CentralManagerCoordinator(backend: backend, coffeeEvents: box.makeEvents())

        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        backend.emitConnect(coffeeID)
        await coordinator.drainPendingBackendEvents()

        // Remote drop occurs first (not a local cancel).
        backend.emitDisconnect(coffeeID, reason: "remote g1 drop")
        await coordinator.drainPendingBackendEvents()
        #expect(box.disconnects.count == 1)
        #expect(box.disconnects[0].generation == 1)

        // Immediate same-UUID reconnect g2: g2's later real drop MUST NOT be swallowed!
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 2, token: 2)
        backend.emitDisconnect(coffeeID, reason: "real g2 drop before or after connect")
        await coordinator.drainPendingBackendEvents()
        #expect(box.disconnects.count == 2)
        #expect(box.disconnects[1].generation == 2)
    }

    @Test
    func didFailToConnectClearsSuppressionStateForSubsequentGeneration() async throws {
        // Tracker check: cancel(g1) -> connect(g2) -> didFailToConnect(g2) resets cleanly for g3.
        var tracker = PeripheralDisconnectTracker()
        tracker.recordConnectAttempt(for: coffeeID)
        tracker.recordLocalDisconnect(for: coffeeID)
        tracker.recordConnectAttempt(for: coffeeID)
        let shouldRemove = tracker.recordDidFailToConnect(for: coffeeID)
        #expect(shouldRemove == true)

        tracker.recordConnectAttempt(for: coffeeID)
        let g3Drop = tracker.handleDidDisconnect(for: coffeeID)
        #expect(g3Drop.shouldRemoveRetained == true)
        #expect(g3Drop.shouldForward == true)

        // Coordinator end-to-end check: cancel(g1) -> connect(g2) -> didFailToConnect(g2) -> connect(g3) -> disconnect(g3).
        let backend = MockBLECentralBackend()
        backend.register(MockPeripheralBackend(identifier: coffeeID))
        let box = CompletionBox()
        let coordinator = CentralManagerCoordinator(backend: backend, coffeeEvents: box.makeEvents())

        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 2, token: 2)
        backend.emitFailToConnect(coffeeID, reason: "g2 failed")
        await coordinator.drainPendingBackendEvents()

        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 3, token: 3)
        backend.emitDisconnect(coffeeID, reason: "genuine g3 drop")
        await coordinator.drainPendingBackendEvents()
        #expect(box.disconnects.count == 1)
        #expect(box.disconnects[0].generation == 3)
    }

    @Test
    func printerLeasePreemptsAutomaticAndFallbackScanThenRestartsOnRelease() async throws {
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)

        try await coordinator.startScan(owner: .automatic, durationMs: 5_000, onDevice: { _ in }, onFinished: { _ in })
        #expect(backend.startScanCount == 1)

        // Uncached coffee waits for connect scan while .automatic scan is active.
        try await coordinator.connectCoffee(address: coffeeID.uuidString, generation: 1, token: 1)

        // Printer lease MUST stop the scan and clear connectFallbackScanActive.
        #expect(try await coordinator.acquireExternalScanLease(owner: .printer) == true)
        #expect(backend.stopScanCount == 1)
        #expect(await coordinator.isConnectFallbackScanActive == false)

        // Releasing printer lease restarts connect-fallback scan for the waiting coffee driver.
        await coordinator.releaseExternalScanLease(owner: .printer)
        #expect(backend.startScanCount == 2)
        #expect(await coordinator.isConnectFallbackScanActive == true)
    }

    @Test
    func monotonicGattDriverBridgeRemapsGenerationsAndAttachesWithoutDoubleConnect() async throws {
        let backend = MockBLECentralBackend()
        backend.register(MockPeripheralBackend(identifier: coffeeID))
        backend.register(MockPeripheralBackend(identifier: scale1ID))
        let coordinator = CentralManagerCoordinator(backend: backend)

        let bridge = MonotonicGattDriverBridge { events in
            CoreBluetoothGattDriver(
                role: .scale,
                backend: backend,
                scaleAdapter: BookooScaleProtocolAdapter,
                managesCentralScanning: false,
                events: events
            )
        }

        final class CallbackRecorder: @unchecked Sendable {
            private let lock = NSLock()
            var completions: [(UInt64, UInt64, GattOperationResult)] = []
            func record(_ gen: UInt64, _ token: UInt64, _ result: GattOperationResult) {
                lock.withLock { completions.append((gen, token, result)) }
            }
        }
        let recorder = CallbackRecorder()

        // Session #1 connects with session-local generation=1, token=1 -> driverGen=1, driverToken=1
        let d1 = bridge.rebind(
            onComplete: { gen, token, result in recorder.record(gen, token, result) },
            onDisconnected: { _, _ in },
            onNotification: { _, _, _, _ in }
        )
        #expect(try bridge.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
        #expect(bridge.highestIssuedGeneration == 1)
        #expect(bridge.highestIssuedToken == 1)
        try await coordinator.attachScaleDriver(d1, address: scale1ID.uuidString, protocolId: BookooScaleProtocolAdapter.id, generation: 1)
        backend.emitConnect(scale1ID)
        await coordinator.drainPendingBackendEvents()
        #expect(recorder.completions.contains { $0.0 == 1 && $0.1 == 1 && $0.2 == .succeeded(characteristics: []) })

        // Session #2 (e.g. adapter switch) resets session-local generation=1, token=1 -> MUST map to driverGen=2, driverToken=2!
        let d2 = bridge.rebind(
            onComplete: { gen, token, result in recorder.record(gen, token, result) },
            onDisconnected: { _, _ in },
            onNotification: { _, _, _, _ in }
        )
        #expect(try bridge.connect(generation: 1, token: 1, address: scale1ID.uuidString) == .accepted)
        #expect(bridge.highestIssuedGeneration == 2)
        #expect(bridge.highestIssuedToken == 2)
        try await coordinator.attachScaleDriver(d2, address: scale1ID.uuidString, protocolId: BookooScaleProtocolAdapter.id, generation: 2)
        backend.emitConnect(scale1ID)
        await coordinator.drainPendingBackendEvents()
        #expect(recorder.completions.filter { $0.0 == 1 && $0.1 == 1 && $0.2 == .succeeded(characteristics: []) }.count == 2)
        try bridge.close(generation: 1)
    }

    @Test
    func validateCanConnectCoffeeEnforcesExtractionAndModeGatesWithoutMutatingOwner() async throws {
        let backend = MockBLECentralBackend()
        let coordinator = CentralManagerCoordinator(backend: backend)
        let log = EventLog()
        let driver = SpyTransportDriver(label: "coffee", log: log)
        let otherCoffeeID = UUID(uuidString: "99999999-8888-7777-6666-555555555555")!

        try await coordinator.attachCoffeeDriver(driver, address: coffeeID.uuidString, generation: 1)
        let ownerBefore = await coordinator.activeCoffeeOwnerSnapshotForTesting
        #expect(ownerBefore?.address == coffeeID.uuidString)
        #expect(ownerBefore?.generation == 1)

        // Active `.running` extraction rejects connecting a different coffee machine without mutating coffeeOwner.
        await coordinator.updateExtractionState(.running, coffeeAddress: coffeeID.uuidString)
        await #expect(throws: BluetoothCoordinatorError.extractionInProgress(.running)) {
            try await coordinator.validateCanConnectCoffee(address: otherCoffeeID.uuidString)
        }
        let ownerAfterReject = await coordinator.activeCoffeeOwnerSnapshotForTesting
        #expect(ownerAfterReject?.address == coffeeID.uuidString)
        #expect(ownerAfterReject?.generation == 1)

        // `.outcomeUnknown` allows same-device recovery validation, rejects a different machine.
        await coordinator.updateExtractionState(.outcomeUnknown, coffeeAddress: coffeeID.uuidString)
        try await coordinator.validateCanConnectCoffee(address: coffeeID.uuidString)
        await #expect(throws: BluetoothCoordinatorError.extractionInProgress(.outcomeUnknown)) {
            try await coordinator.validateCanConnectCoffee(address: otherCoffeeID.uuidString)
        }

        // Mock mode rejects live coffee connects.
        await coordinator.updateExtractionState(.idle, coffeeAddress: nil)
        try await coordinator.setRuntimeMode(.mock)
        await #expect(throws: BluetoothCoordinatorError.mockModeActive) {
            try await coordinator.validateCanConnectCoffee(address: coffeeID.uuidString)
        }
    }
}
