import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

public enum BluetoothRuntimeMode: String, Equatable, Hashable, Sendable {
    case live
    case mock
}

public enum ScanLeaseOwner: String, Equatable, Hashable, Sendable {
    case manual
    case automatic
    case printer
}

public struct ScaleDeviceSelection: Equatable, Hashable, Sendable {
    public let address: String
    public let protocolId: String

    public init(address: String, protocolId: String) {
        self.address = address
        self.protocolId = protocolId
    }
}

public struct DiscoveredBluetoothDevice: Equatable, Sendable {
    public let id: UUID
    public let advertisedName: String
    public let rssi: Int
    public let candidateRole: DeviceRole
    public let scaleProtocolId: String?

    public init(
        id: UUID,
        advertisedName: String,
        rssi: Int,
        candidateRole: DeviceRole,
        scaleProtocolId: String? = nil
    ) {
        self.id = id
        self.advertisedName = advertisedName
        self.rssi = rssi
        self.candidateRole = candidateRole
        self.scaleProtocolId = scaleProtocolId
    }
}

public enum BluetoothCoordinatorError: Error, Equatable, Sendable {
    case extractionInProgress(ExtractionState)
    case mockModeActive
    case scanAlreadyRunning(ScanLeaseOwner)
    case invalidScanDuration(Int64)
    case bluetoothUnavailable(BLEAdapterState)
    case invalidDeviceIdentity(String)
    case unknownScaleProtocol(String)
    case scaleSlotBlocked
    case transportCloseFailed(String)
    case connectionRejected(String)
    case coordinatorClosed
}

/// Revokes ownership before closing; an uncertain close permanently blocks replacement.
private final class SingleScaleSlot {
    struct Lease {
        let selection: ScaleDeviceSelection
        let ticket: UInt64
        let generation: UInt64
        let driver: any GattTransportDriver
    }

    var current: Lease?
    var blocked: Bool = false
    var stranded: (driver: any GattTransportDriver, generation: UInt64)?
    private var serial: UInt64 = 0
    private var transitioning: Bool = false

    func closeCurrent() throws {
        guard !transitioning else {
            throw BluetoothCoordinatorError.scaleSlotBlocked
        }
        transitioning = true
        defer { transitioning = false }
        let old = current
        current = nil
        if let old {
            do {
                try old.driver.close(generation: old.generation)
            } catch {
                stranded = (old.driver, old.generation)
                blocked = true
                throw error
            }
        }
    }

    func replace(
        selection: ScaleDeviceSelection,
        generation: UInt64,
        create: () throws -> any GattTransportDriver
    ) throws -> Lease {
        guard !blocked, !transitioning else {
            throw BluetoothCoordinatorError.scaleSlotBlocked
        }
        transitioning = true
        defer { transitioning = false }

        let old = current
        current = nil
        if let old {
            do {
                try old.driver.close(generation: old.generation)
            } catch {
                stranded = (old.driver, old.generation)
                blocked = true
                throw error
            }
        }

        serial &+= 1
        let driver = try create()
        let lease = Lease(selection: selection, ticket: serial, generation: generation, driver: driver)
        current = lease
        return lease
    }
}

private struct CoffeeOwner {
    let address: String
    let generation: UInt64
    let driver: any GattTransportDriver
}

private enum BackendEvent: Sendable {
    case stateUpdated(BLEAdapterState)
    case discovered(BLEAdvertisement)
    case connected(UUID)
    case failedToConnect(UUID, String)
    case disconnected(UUID, String)
    case drain(CheckedContinuation<Void, Never>)
}

private final class CoordinatorBackendBridge: BLECentralBackendDelegate, @unchecked Sendable {
    private let continuation: AsyncStream<BackendEvent>.Continuation

    init(continuation: AsyncStream<BackendEvent>.Continuation) {
        self.continuation = continuation
    }

    func centralBackend(_ backend: any BLECentralBackend, didUpdateState state: BLEAdapterState) {
        continuation.yield(.stateUpdated(state))
    }

    func centralBackend(_ backend: any BLECentralBackend, didDiscover advertisement: BLEAdvertisement) {
        continuation.yield(.discovered(advertisement))
    }

    func centralBackend(_ backend: any BLECentralBackend, didConnect peripheralID: UUID) {
        continuation.yield(.connected(peripheralID))
    }

    func centralBackend(_ backend: any BLECentralBackend, didFailToConnect peripheralID: UUID, reason: String) {
        continuation.yield(.failedToConnect(peripheralID, reason))
    }

    func centralBackend(_ backend: any BLECentralBackend, didDisconnect peripheralID: UUID, reason: String) {
        continuation.yield(.disconnected(peripheralID, reason))
    }
}

/// Application-owned coordinator holding at most one coffee owner, one scale owner, and one scan lease.
/// Blocks scans and device switches while extraction is unsettled, and forcibly disconnects live BLE
/// whenever runtime mode switches to `.mock`.
public actor CentralManagerCoordinator {
    public typealias DriverFactory = @Sendable (
        DeviceRole,
        any BLECentralBackend,
        any ScaleProtocolAdapter,
        CoreBluetoothGattEvents
    ) -> any GattTransportDriver

    public private(set) var runtimeMode: BluetoothRuntimeMode = .live
    public private(set) var adapterState: BLEAdapterState
    public private(set) var extractionState: ExtractionState = .idle
    public private(set) var extractionCoffeeAddress: String?

    public var bluetoothState: BLEAdapterState { backend.state }
    public var scaleSlotBlocked: Bool { scaleSlot.blocked }
    public var activeScanOwner: ScanLeaseOwner? { scanOwner }
    public var hasExternalScanLease: Bool { externalLeaseActive }
    var isConnectFallbackScanActive: Bool { connectFallbackScanActive }
    var activeCoffeeOwnerSnapshotForTesting: (address: String, generation: UInt64)? {
        coffeeOwner.map { ($0.address, $0.generation) }
    }

    private let backend: any BLECentralBackend
    private let traceStore: TraceStore?
    private let driverFactory: DriverFactory
    private let coffeeEvents: CoreBluetoothGattEvents
    private let scaleEvents: CoreBluetoothGattEvents

    private var coffeeOwner: CoffeeOwner?
    private let scaleSlot = SingleScaleSlot()

    private var scanOwner: ScanLeaseOwner?
    private var externalLeaseActive: Bool = false
    private var connectFallbackScanActive: Bool = false
    private var scanGeneration: UInt64 = 0
    private var scanRememberedScale: ScaleDeviceSelection?
    private var scanOnDevice: (@Sendable (DiscoveredBluetoothDevice) -> Void)?
    private var scanOnFinished: (@Sendable (String?) -> Void)?
    private var bluetoothStateObserver: (@Sendable (BLEAdapterState) -> Void)?
    private var scanTimeoutTask: Task<Void, Never>?
    private var loggedTimemoreScans: Set<String> = []
    private var loggedScaleScans: Set<String> = []

    private var closed: Bool = false
    private let eventContinuation: AsyncStream<BackendEvent>.Continuation
    private let bridge: CoordinatorBackendBridge

    public init(
        backend: any BLECentralBackend,
        traceStore: TraceStore? = nil,
        coffeeEvents: CoreBluetoothGattEvents = CoreBluetoothGattEvents(),
        scaleEvents: CoreBluetoothGattEvents = CoreBluetoothGattEvents(),
        driverFactory: DriverFactory? = nil
    ) {
        self.backend = backend
        self.adapterState = backend.state
        self.traceStore = traceStore
        self.coffeeEvents = coffeeEvents
        self.scaleEvents = scaleEvents
        self.driverFactory = driverFactory ?? { role, backend, adapter, events in
            CoreBluetoothGattDriver(
                role: role,
                backend: backend,
                scaleAdapter: adapter,
                managesCentralScanning: false,
                traceStore: traceStore,
                events: events
            )
        }

        let (stream, continuation) = AsyncStream.makeStream(of: BackendEvent.self)
        self.eventContinuation = continuation
        self.bridge = CoordinatorBackendBridge(continuation: continuation)
        backend.delegate = bridge

        Task { [weak self] in
            for await event in stream {
                if case .drain(let cont) = event {
                    cont.resume()
                    continue
                }
                guard let self else { break }
                await self.handleBackendEvent(event)
            }
        }
    }

    deinit {
        eventContinuation.finish()
    }

    /// Waits for all backend delegate events submitted prior to this call to be processed in FIFO order.
    public func drainPendingBackendEvents() async {
        guard !closed else { return }
        await withCheckedContinuation { continuation in
            let result = eventContinuation.yield(.drain(continuation))
            if case .terminated = result {
                continuation.resume()
            }
        }
    }

    public func setBluetoothStateObserver(_ observer: (@Sendable (BLEAdapterState) -> Void)?) {
        guard !closed else {
            bluetoothStateObserver = nil
            return
        }
        bluetoothStateObserver = observer
    }

    public func updateExtractionState(_ state: ExtractionState, coffeeAddress: String? = nil) {
        self.extractionState = state
        self.extractionCoffeeAddress = coffeeAddress.flatMap { DeviceIdentity(parsing: $0)?.canonical }
    }

    public func setRuntimeMode(_ mode: BluetoothRuntimeMode) async throws {
        guard !closed else { throw BluetoothCoordinatorError.coordinatorClosed }
        guard mode != runtimeMode else { return }

        if mode == .mock {
            runtimeMode = .mock
            stopActiveScan(reason: "mock mode active", preserveConnectFallback: false)
            stopConnectFallbackScanIfActive()
            externalLeaseActive = false
            scanOwner = nil

            var firstError: String?

            if let coffee = coffeeOwner {
                coffeeOwner = nil
                do {
                    try coffee.driver.close(generation: coffee.generation)
                } catch {
                    firstError = firstError ?? "coffee close failed: \(error.localizedDescription)"
                }
            }

            do {
                try scaleSlot.closeCurrent()
            } catch {
                firstError = firstError ?? "scale close failed: \(error.localizedDescription)"
            }

            traceStore?.record(kind: "ble.mock_teardown", fields: [
                "hadError": firstError == nil ? "false" : "true",
            ])

            if let firstError {
                throw BluetoothCoordinatorError.transportCloseFailed(firstError)
            }
        } else {
            runtimeMode = .live
            traceStore?.record(kind: "ble.live_mode_enabled", fields: [:])
        }
    }

    // MARK: - Scan Lease Arbitration

    public func acquireExternalScanLease(owner: ScanLeaseOwner = .printer) throws -> Bool {
        try requireLiveAndOpen()
        if DeviceConnectionGate.unsettled(extractionState) {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        if scanOwner == .automatic && !externalLeaseActive {
            stopActiveScan(reason: "preempted by \(owner.rawValue)", preserveConnectFallback: false)
        }
        if scanOwner != nil || externalLeaseActive {
            return false
        }
        if connectFallbackScanActive {
            connectFallbackScanActive = false
            backend.stopScan()
        }
        scanOwner = owner
        externalLeaseActive = true
        return true
    }

    public func releaseExternalScanLease(owner: ScanLeaseOwner = .printer) {
        guard externalLeaseActive, scanOwner == owner else { return }
        externalLeaseActive = false
        scanOwner = nil
        if runtimeMode == .live && !closed && hasWaitingConnectScan {
            startConnectFallbackScanIfNeeded()
        }
    }

    public func startScan(
        owner: ScanLeaseOwner = .manual,
        durationMs: Int64 = 5_000,
        rememberedScale: ScaleDeviceSelection? = nil,
        onDevice: @escaping @Sendable (DiscoveredBluetoothDevice) -> Void,
        onFinished: @escaping @Sendable (String?) -> Void
    ) throws {
        try requireLiveAndOpen()
        if DeviceConnectionGate.unsettled(extractionState) {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        guard (1_000...30_000).contains(durationMs) else {
            throw BluetoothCoordinatorError.invalidScanDuration(durationMs)
        }
        if owner == .manual && scanOwner == .automatic && !externalLeaseActive {
            stopActiveScan(reason: "preempted by manual scan")
        }
        if let currentOwner = scanOwner, (externalLeaseActive || currentOwner != owner || scanOnFinished != nil) {
            throw BluetoothCoordinatorError.scanAlreadyRunning(currentOwner)
        }
        guard backend.state == .poweredOn else {
            throw BluetoothCoordinatorError.bluetoothUnavailable(backend.state)
        }

        scanGeneration &+= 1
        let gen = scanGeneration
        scanOwner = owner
        scanRememberedScale = rememberedScale
        scanOnDevice = onDevice
        scanOnFinished = onFinished
        loggedTimemoreScans.removeAll()
        loggedScaleScans.removeAll()

        backend.startScan(serviceUUIDs: nil)

        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(durationMs))
            await self?.finishScanIfCurrent(generation: gen, reason: nil)
        }
    }

    public func cancelScan(owner: ScanLeaseOwner) {
        guard scanOwner == owner else { return }
        if externalLeaseActive {
            releaseExternalScanLease(owner: owner)
            return
        }
        stopActiveScan(reason: "scan cancelled")
    }

    // MARK: - Single Coffee & Single Scale Owner Connections

    /// Validates that the coordinator is open in `.live` mode and the coffee slot can safely connect
    /// to `address`, throwing the exact gating error without mutating `coffeeOwner`.
    public func validateCanConnectCoffee(address: String) throws {
        try requireLiveAndOpen()
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionState,
            originalAddress: extractionCoffeeAddress,
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
    }

    /// Validates that the coordinator is open in `.live` mode and the scale slot can safely be replaced,
    /// throwing the exact gating error (`coordinatorClosed`, `mockModeActive`, `extractionInProgress`, `scaleSlotBlocked`).
    public func validateCanReplaceScale() throws {
        try requireLiveAndOpen()
        guard DeviceConnectionGate.mayChangeScale(state: extractionState) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        guard !scaleSlot.blocked else {
            throw BluetoothCoordinatorError.scaleSlotBlocked
        }
    }

    /// Returns `true` when the coordinator is open in `.live` mode and the scale slot can safely be replaced.
    public func canReplaceScale() -> Bool {
        (try? validateCanReplaceScale()) != nil
    }

    /// Closes and detaches the current coffee driver without permanently closing the coordinator.
    /// When `expectedDriver` is provided, detaches only if it still owns the coffee slot.
    public func detachCoffeeDriver(expectedDriver: (any GattTransportDriver)? = nil) throws {
        guard let owner = coffeeOwner else { return }
        if let expectedDriver, (owner.driver as AnyObject) !== (expectedDriver as AnyObject) {
            return
        }
        coffeeOwner = nil
        stopConnectFallbackScanIfIdle()
        do {
            try owner.driver.close(generation: owner.generation)
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            traceStore?.record(kind: "ble.close_error", fields: ["role": "coffee", "detail": "detach_close_failed"])
            throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
        }
    }

    /// Closes and detaches the current scale driver without permanently closing the coordinator.
    /// When `expectedDriver` is provided, detaches only if it still owns the scale slot.
    public func detachScaleDriver(expectedDriver: (any GattTransportDriver)? = nil) throws {
        if let expectedDriver {
            guard let current = scaleSlot.current,
                  (current.driver as AnyObject) === (expectedDriver as AnyObject) else {
                return
            }
        }
        defer { stopConnectFallbackScanIfIdle() }
        do {
            try scaleSlot.closeCurrent()
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "detach_close_failed"])
            throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
        }
    }

    /// Registers a `DeviceSession`-owned coffee driver with the coordinator for backend event routing
    /// and single-owner enforcement, WITHOUT calling `driver.connect` a second time.
    public func attachCoffeeDriver(
        _ driver: any GattTransportDriver,
        address: String,
        generation: UInt64
    ) throws {
        try requireLiveAndOpen()
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionState,
            originalAddress: extractionCoffeeAddress,
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }

        if let existing = coffeeOwner, (existing.driver as AnyObject) !== (driver as AnyObject) {
            coffeeOwner = nil
            do {
                try existing.driver.close(generation: existing.generation)
            } catch {
                traceStore?.record(kind: "ble.close_error", fields: ["role": "coffee", "detail": "replace_close_failed"])
                throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
            }
        }
        coffeeOwner = CoffeeOwner(address: identity.canonical, generation: generation, driver: driver)
        if let cbDriver = driver as? CoreBluetoothGattDriver, cbDriver.isWaitingForConnectScan {
            startConnectFallbackScanIfNeeded()
        }
    }

    /// Restores prior live coffee driver ownership when a post-`await` gate rejects replacement.
    func restoreCoffeeDriver(
        _ driver: any GattTransportDriver,
        address: String,
        generation: UInt64
    ) {
        guard runtimeMode == .live, !closed else { return }
        guard let existing = coffeeOwner, (existing.driver as AnyObject) === (driver as AnyObject) else {
            return
        }
        coffeeOwner = CoffeeOwner(address: address, generation: generation, driver: driver)
    }

    /// Registers a `DeviceSession`-owned scale driver with the coordinator for backend event routing
    /// and single-slot enforcement, WITHOUT calling `driver.connect` a second time.
    public func attachScaleDriver(
        _ driver: any GattTransportDriver,
        address: String,
        protocolId: String,
        generation: UInt64
    ) throws {
        try requireLiveAndOpen()
        guard DeviceConnectionGate.mayChangeScale(state: extractionState) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard ScaleAdapterRegistry.adapter(id: protocolId) != nil else {
            throw BluetoothCoordinatorError.unknownScaleProtocol(protocolId)
        }
        guard !scaleSlot.blocked else {
            throw BluetoothCoordinatorError.scaleSlotBlocked
        }

        let selection = ScaleDeviceSelection(address: identity.canonical, protocolId: protocolId)
        if let existing = scaleSlot.current, (existing.driver as AnyObject) === (driver as AnyObject) {
            scaleSlot.current = SingleScaleSlot.Lease(
                selection: selection,
                ticket: existing.ticket,
                generation: generation,
                driver: driver
            )
        } else {
            do {
                _ = try scaleSlot.replace(selection: selection, generation: generation) { driver }
            } catch let error as BluetoothCoordinatorError {
                throw error
            } catch {
                traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "replace_close_failed"])
                throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
            }
        }
        if let cbDriver = driver as? CoreBluetoothGattDriver, cbDriver.isWaitingForConnectScan {
            startConnectFallbackScanIfNeeded()
        }
    }

    /// Starts the coordinator's fallback discovery scan if either attached driver entered `live_scan`.
    public func notifyDriverWaitingForScanIfNeeded() {
        guard runtimeMode == .live, !closed, hasWaitingConnectScan else { return }
        startConnectFallbackScanIfNeeded()
    }

    /// Reconciles `connectFallbackScanActive` with attached drivers after a session transitions to
    /// `.disconnected` / `.failed`, preventing leaked scans from stalling future discovery retries.
    public func syncConnectFallbackScanState() {
        if runtimeMode == .live && !closed && hasWaitingConnectScan {
            startConnectFallbackScanIfNeeded()
        } else {
            stopConnectFallbackScanIfIdle()
        }
    }

    public func connectCoffee(
        address: String,
        generation: UInt64,
        token: UInt64
    ) throws {
        try requireLiveAndOpen()
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard DeviceConnectionGate.mayConnectCoffee(
            state: extractionState,
            originalAddress: extractionCoffeeAddress,
            requestedAddress: identity.canonical
        ) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }

        if let existing = coffeeOwner {
            coffeeOwner = nil
            do {
                try existing.driver.close(generation: existing.generation)
            } catch {
                traceStore?.record(kind: "ble.close_error", fields: ["role": "coffee", "detail": "replace_close_failed"])
                throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
            }
        }

        let driver = driverFactory(.coffee, backend, BookooScaleProtocolAdapter, coffeeEvents)
        let owner = CoffeeOwner(address: identity.canonical, generation: generation, driver: driver)
        coffeeOwner = owner

        do {
            let submission = try driver.connect(generation: generation, token: token, address: identity.canonical)
            if case .rejected(let reason) = submission {
                coffeeOwner = nil
                do {
                    try driver.close(generation: generation)
                } catch {
                    traceStore?.record(kind: "ble.close_error", fields: ["role": "coffee", "detail": "reject_cleanup_failed"])
                    throw BluetoothCoordinatorError.transportCloseFailed(
                        "connect rejected (\(reason)); close failed: \(error.localizedDescription)"
                    )
                }
                throw BluetoothCoordinatorError.connectionRejected(reason)
            }
            if let cbDriver = driver as? CoreBluetoothGattDriver, cbDriver.isWaitingForConnectScan {
                startConnectFallbackScanIfNeeded()
            }
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            coffeeOwner = nil
            do {
                try driver.close(generation: generation)
            } catch let closeError {
                traceStore?.record(kind: "ble.close_error", fields: ["role": "coffee", "detail": "connect_cleanup_failed"])
                throw BluetoothCoordinatorError.transportCloseFailed(
                    "connect failed (\(error.localizedDescription)); close failed: \(closeError.localizedDescription)"
                )
            }
            throw BluetoothCoordinatorError.connectionRejected(error.localizedDescription)
        }
    }

    public func connectScale(
        address: String,
        protocolId: String,
        generation: UInt64,
        token: UInt64
    ) throws {
        try requireLiveAndOpen()
        guard DeviceConnectionGate.mayChangeScale(state: extractionState) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        guard let identity = DeviceIdentity(parsing: address), identity.isUUID else {
            throw BluetoothCoordinatorError.invalidDeviceIdentity("Invalid CoreBluetooth UUID")
        }
        guard let adapter = ScaleAdapterRegistry.adapter(id: protocolId) else {
            throw BluetoothCoordinatorError.unknownScaleProtocol(protocolId)
        }
        guard !scaleSlot.blocked else {
            throw BluetoothCoordinatorError.scaleSlotBlocked
        }

        let selection = ScaleDeviceSelection(address: identity.canonical, protocolId: protocolId)
        let lease: SingleScaleSlot.Lease
        do {
            lease = try scaleSlot.replace(selection: selection, generation: generation) {
                driverFactory(.scale, backend, adapter, scaleEvents)
            }
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "replace_close_failed"])
            throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
        }

        do {
            let submission = try lease.driver.connect(generation: generation, token: token, address: identity.canonical)
            if case .rejected(let reason) = submission {
                do {
                    try scaleSlot.closeCurrent()
                } catch {
                    traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "reject_cleanup_failed"])
                    throw BluetoothCoordinatorError.transportCloseFailed(
                        "connect rejected (\(reason)); close failed: \(error.localizedDescription)"
                    )
                }
                throw BluetoothCoordinatorError.connectionRejected(reason)
            }
            if let cbDriver = lease.driver as? CoreBluetoothGattDriver, cbDriver.isWaitingForConnectScan {
                startConnectFallbackScanIfNeeded()
            }
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            do {
                try scaleSlot.closeCurrent()
            } catch let closeError {
                traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "connect_cleanup_failed"])
                throw BluetoothCoordinatorError.transportCloseFailed(
                    "connect failed (\(error.localizedDescription)); close failed: \(closeError.localizedDescription)"
                )
            }
            throw BluetoothCoordinatorError.connectionRejected(error.localizedDescription)
        }
    }

    public func disconnectCoffee() throws {
        try requireLiveAndOpen()
        guard DeviceConnectionGate.mayDisconnect(state: extractionState) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        guard let owner = coffeeOwner else { return }
        coffeeOwner = nil
        owner.driver.disconnect(generation: owner.generation)
        stopConnectFallbackScanIfIdle()
    }

    public func disconnectScale() throws {
        try requireLiveAndOpen()
        guard DeviceConnectionGate.mayDisconnect(state: extractionState) else {
            throw BluetoothCoordinatorError.extractionInProgress(extractionState)
        }
        defer { stopConnectFallbackScanIfIdle() }
        do {
            try scaleSlot.closeCurrent()
        } catch let error as BluetoothCoordinatorError {
            throw error
        } catch {
            traceStore?.record(kind: "ble.close_error", fields: ["role": "scale", "detail": "disconnect_close_failed"])
            throw BluetoothCoordinatorError.transportCloseFailed(error.localizedDescription)
        }
    }

    public func close() throws {
        guard !closed else { return }
        closed = true
        bluetoothStateObserver = nil
        stopActiveScan(reason: "coordinator closed", preserveConnectFallback: false)
        stopConnectFallbackScanIfActive()
        externalLeaseActive = false
        scanOwner = nil

        var firstError: String?
        if let coffee = coffeeOwner {
            coffeeOwner = nil
            do {
                try coffee.driver.close(generation: coffee.generation)
            } catch {
                firstError = firstError ?? error.localizedDescription
            }
        }
        do {
            try scaleSlot.closeCurrent()
        } catch {
            firstError = firstError ?? error.localizedDescription
        }
        eventContinuation.finish()
        if let firstError {
            throw BluetoothCoordinatorError.transportCloseFailed(firstError)
        }
    }

    // MARK: - Backend Event Routing

    private func handleBackendEvent(_ event: BackendEvent) {
        switch event {
        case .stateUpdated(let state):
            adapterState = state
            if state != .poweredOn {
                if scanOwner != nil && !externalLeaseActive {
                    stopActiveScan(reason: "Bluetooth unavailable")
                }
                if connectFallbackScanActive {
                    connectFallbackScanActive = false
                    backend.stopScan()
                }
            }
            if !closed {
                bluetoothStateObserver?(state)
            }

        case .discovered(let advertisement):
            guard runtimeMode == .live, !closed else { return }
            routeConnectScanAdvertisement(advertisement)
            routeDiscoveryAdvertisement(advertisement)

        case .connected(let peripheralID):
            if let coffee = coffeeOwner, let driver = coffee.driver as? CoreBluetoothGattDriver,
               driver.currentPeripheralID == peripheralID {
                driver.handleDidConnect(generation: coffee.generation, peripheralID: peripheralID)
                stopConnectFallbackScanIfIdle()
            } else if let lease = scaleSlot.current, let driver = lease.driver as? CoreBluetoothGattDriver,
                      driver.currentPeripheralID == peripheralID {
                driver.handleDidConnect(generation: lease.generation, peripheralID: peripheralID)
                stopConnectFallbackScanIfIdle()
            }

        case .failedToConnect(let peripheralID, let reason):
            if let coffee = coffeeOwner, let driver = coffee.driver as? CoreBluetoothGattDriver,
               driver.currentPeripheralID == peripheralID {
                driver.handleDidFailToConnect(generation: coffee.generation, peripheralID: peripheralID, reason: reason)
            } else if let lease = scaleSlot.current, let driver = lease.driver as? CoreBluetoothGattDriver,
                      driver.currentPeripheralID == peripheralID {
                driver.handleDidFailToConnect(generation: lease.generation, peripheralID: peripheralID, reason: reason)
            }

        case .disconnected(let peripheralID, let reason):
            if let coffee = coffeeOwner, let driver = coffee.driver as? CoreBluetoothGattDriver,
               driver.currentPeripheralID == peripheralID {
                driver.handleDidDisconnect(generation: coffee.generation, peripheralID: peripheralID, reason: reason)
            } else if let lease = scaleSlot.current, let driver = lease.driver as? CoreBluetoothGattDriver,
                      driver.currentPeripheralID == peripheralID {
                driver.handleDidDisconnect(generation: lease.generation, peripheralID: peripheralID, reason: reason)
            }

        case .drain:
            break
        }
    }

    private func routeConnectScanAdvertisement(_ advertisement: BLEAdvertisement) {
        if let coffee = coffeeOwner, let driver = coffee.driver as? CoreBluetoothGattDriver,
           driver.isWaitingForConnectScan, driver.currentPeripheralID == advertisement.peripheralID {
            driver.handleDidDiscoverAdvertisement(generation: coffee.generation, advertisement: advertisement)
            stopConnectFallbackScanIfIdle()
        }
        if let lease = scaleSlot.current, let driver = lease.driver as? CoreBluetoothGattDriver,
           driver.isWaitingForConnectScan, driver.currentPeripheralID == advertisement.peripheralID {
            driver.handleDidDiscoverAdvertisement(generation: lease.generation, advertisement: advertisement)
            stopConnectFallbackScanIfIdle()
        }
    }

    private func routeDiscoveryAdvertisement(_ advertisement: BLEAdvertisement) {
        guard scanOwner != nil, !externalLeaseActive, let onDevice = scanOnDevice else { return }

        let name = ScaleAdvertisementClassifier.discoveryName(
            deviceName: advertisement.deviceName,
            localName: advertisement.localName,
            serviceUUIDs: advertisement.serviceUUIDs,
            timemoreManufacturerData: advertisement.timemoreManufacturerData
        )
        let known = scanRememberedScale.flatMap { selection -> ScaleDeviceSelection? in
            selection.address.caseInsensitiveCompare(advertisement.peripheralID.uuidString) == .orderedSame ? selection : nil
        }
        let protocolId = known?.protocolId ?? ScaleAdvertisementClassifier.protocolId(
            name: name,
            serviceUUIDs: advertisement.serviceUUIDs,
            timemoreManufacturerData: advertisement.timemoreManufacturerData
        )

        if let summary = ScaleAdvertisementClassifier.timemoreScanDiagnostic(
            deviceName: advertisement.deviceName,
            localName: advertisement.localName,
            serviceUUIDs: advertisement.serviceUUIDs,
            timemoreManufacturerData: advertisement.timemoreManufacturerData,
            matchedProtocolId: protocolId
        ), loggedTimemoreScans.count < 16, loggedTimemoreScans.insert(summary).inserted {
            traceStore?.record(kind: "scale.scan.timemore", fields: ["summary": summary])
        }

        if let summary = ScaleAdvertisementClassifier.scaleScanDiagnostic(
            deviceName: advertisement.deviceName,
            localName: advertisement.localName,
            serviceUUIDs: advertisement.serviceUUIDs,
            matchedProtocolId: protocolId
        ), loggedScaleScans.count < 16, loggedScaleScans.insert(summary).inserted {
            traceStore?.record(kind: "scale.scan.candidate", fields: ["summary": summary])
        }

        let role: DeviceRole
        if known != nil {
            role = .scale
        } else if name.localizedCaseInsensitiveContains("HOYI") {
            role = .coffee
        } else if protocolId != nil {
            role = .scale
        } else {
            return
        }

        onDevice(
            DiscoveredBluetoothDevice(
                id: advertisement.peripheralID,
                advertisedName: name,
                rssi: advertisement.rssi,
                candidateRole: role,
                scaleProtocolId: role == .scale ? protocolId : nil
            )
        )
    }

    private var hasWaitingConnectScan: Bool {
        let coffeeWaiting = (coffeeOwner?.driver as? CoreBluetoothGattDriver)?.isWaitingForConnectScan == true
        let scaleWaiting = (scaleSlot.current?.driver as? CoreBluetoothGattDriver)?.isWaitingForConnectScan == true
        return coffeeWaiting || scaleWaiting
    }

    private func startConnectFallbackScanIfNeeded() {
        guard scanOwner == nil, !externalLeaseActive, !connectFallbackScanActive, backend.state == .poweredOn else { return }
        connectFallbackScanActive = true
        backend.startScan(serviceUUIDs: nil)
    }

    private func stopConnectFallbackScanIfActive() {
        guard connectFallbackScanActive else { return }
        connectFallbackScanActive = false
        backend.stopScan()
    }

    private func stopConnectFallbackScanIfIdle() {
        guard scanOwner == nil, !externalLeaseActive, connectFallbackScanActive else { return }
        if !hasWaitingConnectScan {
            connectFallbackScanActive = false
            backend.stopScan()
        }
    }

    private func finishScanIfCurrent(generation: UInt64, reason: String?) {
        guard scanGeneration == generation, scanOwner != nil, !externalLeaseActive else { return }
        stopActiveScan(reason: reason)
    }

    private func stopActiveScan(reason: String?, preserveConnectFallback: Bool = true) {
        scanGeneration &+= 1
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        let finished = scanOnFinished
        let hadScan = scanOnFinished != nil || (scanOwner != nil && !externalLeaseActive)
        scanOnDevice = nil
        scanOnFinished = nil
        scanRememberedScale = nil
        if !externalLeaseActive {
            scanOwner = nil
        }
        if hadScan {
            if preserveConnectFallback && runtimeMode == .live && !closed && !externalLeaseActive && backend.state == .poweredOn && hasWaitingConnectScan {
                connectFallbackScanActive = true
            } else {
                connectFallbackScanActive = false
                backend.stopScan()
            }
            finished?(reason)
        }
    }

    private func requireLiveAndOpen() throws {
        guard !closed else { throw BluetoothCoordinatorError.coordinatorClosed }
        guard runtimeMode == .live else { throw BluetoothCoordinatorError.mockModeActive }
    }
}
