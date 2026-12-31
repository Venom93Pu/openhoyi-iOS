import CoreBluetooth
import Dispatch
import Foundation
import HoyiDiagnostics
import HoyiProtocol
import HoyiSession

public enum BLEAdapterState: String, Equatable, Hashable, Sendable {
    case unknown
    case resetting
    case unsupported
    case unauthorized
    case poweredOff
    case poweredOn

    public init(cbState: CBManagerState) {
        switch cbState {
        case .unknown: self = .unknown
        case .resetting: self = .resetting
        case .unsupported: self = .unsupported
        case .unauthorized: self = .unauthorized
        case .poweredOff: self = .poweredOff
        case .poweredOn: self = .poweredOn
        @unknown default: self = .unknown
        }
    }
}

public enum GattWriteType: Equatable, Hashable, Sendable {
    case withResponse
    case withoutResponse

    var cbWriteType: CBCharacteristicWriteType {
        switch self {
        case .withResponse: return .withResponse
        case .withoutResponse: return .withoutResponse
        }
    }
}

public struct BLEAdvertisement: Equatable, Sendable {
    public let peripheralID: UUID
    public let deviceName: String?
    public let localName: String?
    public let serviceUUIDs: [String]
    public let timemoreManufacturerData: [UInt8]?
    public let rssi: Int

    public init(
        peripheralID: UUID,
        deviceName: String?,
        localName: String?,
        serviceUUIDs: [String] = [],
        timemoreManufacturerData: [UInt8]? = nil,
        rssi: Int
    ) {
        self.peripheralID = peripheralID
        self.deviceName = deviceName
        self.localName = localName
        self.serviceUUIDs = serviceUUIDs.map { ScaleBluetoothUUID.canonical($0) ?? $0 }
        self.timemoreManufacturerData = timemoreManufacturerData
        self.rssi = rssi
    }

    /// Extracts little-endian 0xFFFF TIMEMORE manufacturer payload from `CBAdvertisementDataManufacturerDataKey`.
    public static func extractTimemoreManufacturerData(from advertisementData: [String: Any]) -> [UInt8]? {
        guard let data = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data,
              data.count >= 2 else {
            return nil
        }
        let bytes = [UInt8](data)
        let companyID = Int(bytes[0]) | (Int(bytes[1]) << 8)
        guard companyID == ScaleAdvertisementClassifier.timemoreManufacturerID else {
            return nil
        }
        return Array(bytes.dropFirst(2))
    }
}

public struct DiscoveredGattCharacteristic: Equatable, Sendable {
    public let uuid: String
    public let write: Bool
    public let writeWithoutResponse: Bool
    public let notify: Bool
    public let indicate: Bool

    public init(
        uuid: String,
        write: Bool = false,
        writeWithoutResponse: Bool = false,
        notify: Bool = false,
        indicate: Bool = false
    ) {
        self.uuid = ScaleBluetoothUUID.canonical(uuid) ?? uuid
        self.write = write
        self.writeWithoutResponse = writeWithoutResponse
        self.notify = notify
        self.indicate = indicate
    }
}

public struct DiscoveredGattService: Equatable, Sendable {
    public let uuid: String
    public let characteristics: [DiscoveredGattCharacteristic]

    public init(uuid: String, characteristics: [DiscoveredGattCharacteristic]) {
        self.uuid = ScaleBluetoothUUID.canonical(uuid) ?? uuid
        self.characteristics = characteristics
    }
}

public enum GattDiscoveryError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidServiceUUID(String)
    case invalidCharacteristicUUID(service: String, characteristic: String)
    case duplicateService(String)
    case duplicateCharacteristic(service: String, characteristic: String)
    case missingRequiredService
    case ambiguousAdapterBinding(String)

    public var description: String {
        switch self {
        case .invalidServiceUUID(let uuid):
            return "Invalid service UUID: \(uuid)"
        case .invalidCharacteristicUUID(let service, let characteristic):
            return "Invalid characteristic UUID: \(service)/\(characteristic)"
        case .duplicateService(let uuid):
            return "Duplicate matching service UUID: \(uuid)"
        case .duplicateCharacteristic(let service, let characteristic):
            return "Duplicate characteristic UUID: \(service)/\(characteristic)"
        case .missingRequiredService:
            return "Required GATT service missing"
        case .ambiguousAdapterBinding(let detail):
            return "Adapter GATT binding missing or ambiguous: \(detail)"
        }
    }
}

public protocol BLEPeripheralBackend: AnyObject, Sendable {
    var identifier: UUID { get }
    var canSendWriteWithoutResponse: Bool { get }
    func maximumWriteValueLength(for writeType: GattWriteType) -> Int
    func discoverServices(_ serviceUUIDs: [String]?)
    func discoverCharacteristics(_ characteristicUUIDs: [String]?, for serviceUUID: String)
    func setNotifyValue(_ enabled: Bool, serviceUUID: String, characteristicUUID: String)
    func writeValue(_ data: Data, serviceUUID: String, characteristicUUID: String, writeType: GattWriteType)
}

public protocol BLECentralBackendDelegate: AnyObject, Sendable {
    func centralBackend(_ backend: any BLECentralBackend, didUpdateState state: BLEAdapterState)
    func centralBackend(_ backend: any BLECentralBackend, didDiscover advertisement: BLEAdvertisement)
    func centralBackend(_ backend: any BLECentralBackend, didConnect peripheralID: UUID)
    func centralBackend(_ backend: any BLECentralBackend, didFailToConnect peripheralID: UUID, reason: String)
    func centralBackend(_ backend: any BLECentralBackend, didDisconnect peripheralID: UUID, reason: String)
}

public protocol BLECentralBackend: AnyObject, Sendable {
    var state: BLEAdapterState { get }
    var delegate: (any BLECentralBackendDelegate)? { get set }
    func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend]
    func startScan(serviceUUIDs: [String]?)
    func stopScan()
    func connect(_ peripheral: any BLEPeripheralBackend)
    func disconnect(peripheralID: UUID) throws
}

public struct CoreBluetoothGattEvents: Sendable {
    public let onComplete: @Sendable (UInt64, UInt64, GattOperationResult) -> Void
    public let onDisconnected: @Sendable (UInt64, String) -> Void
    public let onNotification: @Sendable (UInt64, GattEndpoint, [UInt8], Int64) -> Void

    public init(
        onComplete: @escaping @Sendable (UInt64, UInt64, GattOperationResult) -> Void = { _, _, _ in },
        onDisconnected: @escaping @Sendable (UInt64, String) -> Void = { _, _ in },
        onNotification: @escaping @Sendable (UInt64, GattEndpoint, [UInt8], Int64) -> Void = { _, _, _, _ in }
    ) {
        self.onComplete = onComplete
        self.onDisconnected = onDisconnected
        self.onNotification = onNotification
    }

    /// FIFO bridge into `@HoyiSessionActor` avoiding out-of-order unstructured `Task` delivery and retain cycles.
    public static func forSession(_ session: DeviceSession) -> CoreBluetoothGattEvents {
        enum BridgedEvent: Sendable {
            case complete(UInt64, UInt64, GattOperationResult)
            case disconnected(UInt64, String)
            case notification(UInt64, GattEndpoint, [UInt8], Int64)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: BridgedEvent.self)
        Task { @HoyiSessionActor [weak session] in
            for await event in stream {
                guard let session else { break }
                switch event {
                case .complete(let gen, let token, let result):
                    session.onComplete(generation: gen, token: token, result: result)
                case .disconnected(let gen, let reason):
                    session.onDisconnected(generation: gen, reason: reason)
                case .notification(let gen, let endpoint, let bytes, let capturedAtMs):
                    session.onNotification(
                        generation: gen,
                        endpoint: endpoint,
                        bytes: bytes,
                        capturedAtMs: capturedAtMs
                    )
                }
            }
        }
        return CoreBluetoothGattEvents(
            onComplete: { gen, token, result in
                continuation.yield(.complete(gen, token, result))
            },
            onDisconnected: { gen, reason in
                continuation.yield(.disconnected(gen, reason))
            },
            onNotification: { gen, endpoint, bytes, capturedAtMs in
                continuation.yield(.notification(gen, endpoint, bytes, capturedAtMs))
            }
        )
    }
}

/// CoreBluetooth peripheral wrapper used by `CoreBluetoothCentralBackend`.
/// Keeps native `CBPeripheral` access strictly confined to the shared central serial queue.
final class CoreBluetoothPeripheralHandle: BLEPeripheralBackend, @unchecked Sendable {
    let peripheral: CBPeripheral
    private var cachedServices: [String: CBService] = [:]
    private var cachedCharacteristics: [GattEndpoint: CBCharacteristic] = [:]

    init(peripheral: CBPeripheral) {
        self.peripheral = peripheral
    }

    var identifier: UUID { peripheral.identifier }

    var canSendWriteWithoutResponse: Bool {
        peripheral.canSendWriteWithoutResponse
    }

    func maximumWriteValueLength(for writeType: GattWriteType) -> Int {
        peripheral.maximumWriteValueLength(for: writeType.cbWriteType)
    }

    func updateUniqueService(_ service: CBService, canonicalUUID: String) {
        cachedServices[canonicalUUID] = service
    }

    func updateUniqueCharacteristic(_ characteristic: CBCharacteristic, endpoint: GattEndpoint) {
        cachedCharacteristics[endpoint] = characteristic
    }

    func clearCaches() {
        cachedServices.removeAll()
        cachedCharacteristics.removeAll()
    }

    func discoverServices(_ serviceUUIDs: [String]?) {
        let uuids = serviceUUIDs?.compactMap { CBUUID(string: $0) }
        peripheral.discoverServices(uuids?.isEmpty == false ? uuids : nil)
    }

    func discoverCharacteristics(_ characteristicUUIDs: [String]?, for serviceUUID: String) {
        guard let canonical = ScaleBluetoothUUID.canonical(serviceUUID),
              let service = cachedServices[canonical] else {
            return
        }
        let uuids = characteristicUUIDs?.compactMap { CBUUID(string: $0) }
        peripheral.discoverCharacteristics(uuids?.isEmpty == false ? uuids : nil, for: service)
    }

    func setNotifyValue(_ enabled: Bool, serviceUUID: String, characteristicUUID: String) {
        let endpoint = GattEndpoint(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID)
        guard let characteristic = cachedCharacteristics[endpoint] else { return }
        peripheral.setNotifyValue(enabled, for: characteristic)
    }

    func writeValue(_ data: Data, serviceUUID: String, characteristicUUID: String, writeType: GattWriteType) {
        let endpoint = GattEndpoint(serviceUUID: serviceUUID, characteristicUUID: characteristicUUID)
        guard let characteristic = cachedCharacteristics[endpoint] else { return }
        peripheral.writeValue(data, for: characteristic, type: writeType.cbWriteType)
    }
}

/// Tracks local disconnect/cancel counts across immediate same-UUID reconnects so a delayed
/// `didDisconnectPeripheral` from an earlier connection cannot evict the retained `CBPeripheral`
/// or terminate the newer connection generation. Owned solely by the central backend.
struct PeripheralDisconnectTracker: Equatable, Sendable {
    struct DisconnectDecision: Equatable, Sendable {
        let shouldRemoveRetained: Bool
        let shouldForward: Bool
    }

    private var pendingLocalCancels: [UUID: Int] = [:]
    private var suppressedOldDisconnects: [UUID: Int] = [:]

    mutating func recordConnectAttempt(for id: UUID) {
        if let pending = pendingLocalCancels.removeValue(forKey: id), pending > 0 {
            suppressedOldDisconnects[id, default: 0] += pending
        }
    }

    mutating func recordLocalDisconnect(for id: UUID) {
        pendingLocalCancels[id, default: 0] += 1
    }

    mutating func recordDidConnect(for id: UUID) {
        pendingLocalCancels.removeValue(forKey: id)
        suppressedOldDisconnects.removeValue(forKey: id)
    }

    mutating func recordDidFailToConnect(for id: UUID) -> Bool {
        pendingLocalCancels.removeValue(forKey: id)
        suppressedOldDisconnects.removeValue(forKey: id)
        return true
    }

    mutating func handleDidDisconnect(for id: UUID) -> DisconnectDecision {
        if let suppressed = suppressedOldDisconnects[id], suppressed > 0 {
            if suppressed == 1 {
                suppressedOldDisconnects.removeValue(forKey: id)
            } else {
                suppressedOldDisconnects[id] = suppressed - 1
            }
            return DisconnectDecision(shouldRemoveRetained: false, shouldForward: false)
        }
        if let pending = pendingLocalCancels[id], pending > 0 {
            if pending == 1 {
                pendingLocalCancels.removeValue(forKey: id)
            } else {
                pendingLocalCancels[id] = pending - 1
            }
        }
        return DisconnectDecision(shouldRemoveRetained: true, shouldForward: true)
    }
}

/// Live `CBCentralManager` backend. Instantiate only for live runtime; unit tests inject a mock `BLECentralBackend`.
public final class CoreBluetoothCentralBackend: NSObject, CBCentralManagerDelegate, BLECentralBackend, @unchecked Sendable {
    public let queue: DispatchQueue
    private var centralManager: CBCentralManager!
    private weak var _delegate: (any BLECentralBackendDelegate)?
    private let delegateLock = NSLock()
    private var retainedPeripherals: [UUID: CoreBluetoothPeripheralHandle] = [:]
    private var connectAttemptedPeripherals: Set<UUID> = []
    private var disconnectTracker = PeripheralDisconnectTracker()
    private weak var coffeeDelegate: (any CBPeripheralDelegate)?
    private weak var scaleDelegate: (any CBPeripheralDelegate)?

    public init(
        queue: DispatchQueue = DispatchQueue(label: "io.openhoyi.bluetooth.central"),
        showPowerAlert: Bool = true
    ) {
        self.queue = queue
        super.init()
        self.queue.setSpecific(key: Self.queueKey, value: true)
        let options: [String: Any] = [CBCentralManagerOptionShowPowerAlertKey: showPowerAlert]
        // Do NOT set CBCentralManagerOptionRestoreIdentifierKey unless state restoration is wired.
        self.centralManager = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    public var state: BLEAdapterState {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            return BLEAdapterState(cbState: centralManager.state)
        }
        return queue.sync { BLEAdapterState(cbState: centralManager.state) }
    }

    public var delegate: (any BLECentralBackendDelegate)? {
        get { delegateLock.withLock { _delegate } }
        set { delegateLock.withLock { _delegate = newValue } }
    }

    private static let queueKey = DispatchSpecificKey<Bool>()

    private final class WeakPeripheralDelegateBox: @unchecked Sendable {
        weak var value: (any CBPeripheralDelegate)?
        init(_ value: (any CBPeripheralDelegate)?) {
            self.value = value
        }
    }

    public func bindPeripheralDelegate(_ peripheralDelegate: (any CBPeripheralDelegate)?, for role: DeviceRole) {
        let box = WeakPeripheralDelegateBox(peripheralDelegate)
        runOnQueue {
            switch role {
            case .coffee: self.coffeeDelegate = box.value
            case .scale: self.scaleDelegate = box.value
            }
        }
    }

    public func bindPeripheral(_ peripheralID: UUID, to role: DeviceRole) {
        runOnQueue {
            guard let handle = self.retainedPeripherals[peripheralID] else { return }
            handle.peripheral.delegate = role == .coffee ? self.coffeeDelegate : self.scaleDelegate
        }
    }

    public func retrievePeripherals(withIdentifiers identifiers: [UUID]) -> [any BLEPeripheralBackend] {
        runOnQueueSync {
            var results: [any BLEPeripheralBackend] = []
            var missing: [UUID] = []
            for id in identifiers {
                if let cached = self.retainedPeripherals[id] {
                    results.append(cached)
                } else {
                    missing.append(id)
                }
            }
            if !missing.isEmpty {
                let found = self.centralManager.retrievePeripherals(withIdentifiers: missing)
                for peripheral in found {
                    let handle = self.retainedPeripherals[peripheral.identifier] ?? CoreBluetoothPeripheralHandle(peripheral: peripheral)
                    self.retainedPeripherals[peripheral.identifier] = handle
                    results.append(handle)
                }
            }
            return results
        }
    }

    public func startScan(serviceUUIDs: [String]?) {
        runOnQueue {
            guard self.centralManager.state == .poweredOn else { return }
            let uuids = serviceUUIDs?.compactMap { CBUUID(string: $0) }
            self.centralManager.scanForPeripherals(
                withServices: uuids?.isEmpty == false ? uuids : nil,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        }
    }

    public func stopScan() {
        runOnQueue {
            guard self.centralManager.state == .poweredOn else { return }
            if self.centralManager.isScanning {
                self.centralManager.stopScan()
            }
        }
    }

    public func connect(_ peripheral: any BLEPeripheralBackend) {
        runOnQueue {
            guard let handle = peripheral as? CoreBluetoothPeripheralHandle else { return }
            self.retainedPeripherals[handle.identifier] = handle
            self.connectAttemptedPeripherals.insert(handle.identifier)
            self.disconnectTracker.recordConnectAttempt(for: handle.identifier)
            // Never pass private bonding options.
            self.centralManager.connect(handle.peripheral, options: nil)
        }
    }

    public func disconnect(peripheralID: UUID) throws {
        runOnQueue {
            guard let handle = self.retainedPeripherals[peripheralID] else { return }
            handle.peripheral.delegate = nil
            handle.clearCaches()
            // Only track local cancellation in `disconnectTracker` when CoreBluetooth will actually emit
            // `didDisconnectPeripheral` (`.connected` / `.disconnecting`). Cancelling a pending `.connecting`
            // peripheral (e.g. powered-off machine timeout) does not fire `didDisconnectPeripheral`, so avoid
            // leaking `pendingLocalCancels` and evict the stale handle so retries do a clean retrieval.
            if self.connectAttemptedPeripherals.remove(peripheralID) != nil {
                let willEmitDidDisconnect = handle.peripheral.state == .connected
                    || handle.peripheral.state == .disconnecting
                if willEmitDidDisconnect {
                    self.disconnectTracker.recordLocalDisconnect(for: peripheralID)
                } else {
                    self.retainedPeripherals.removeValue(forKey: peripheralID)
                }
                self.centralManager.cancelPeripheralConnection(handle.peripheral)
            }
        }
    }

    private func runOnQueue(_ block: @escaping @Sendable () -> Void) {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            block()
        } else {
            queue.async(execute: block)
        }
    }

    private func runOnQueueSync<T>(_ block: () -> T) -> T {
        if DispatchQueue.getSpecific(key: Self.queueKey) != nil {
            return block()
        }
        return queue.sync(execute: block)
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        delegate?.centralBackend(self, didUpdateState: BLEAdapterState(cbState: central.state))
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let handle = retainedPeripherals[peripheral.identifier] ?? CoreBluetoothPeripheralHandle(peripheral: peripheral)
        retainedPeripherals[peripheral.identifier] = handle

        let serviceUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .compactMap { ScaleBluetoothUUID.canonical($0.uuidString) } ?? []
        let adv = BLEAdvertisement(
            peripheralID: peripheral.identifier,
            deviceName: peripheral.name,
            localName: advertisementData[CBAdvertisementDataLocalNameKey] as? String,
            serviceUUIDs: serviceUUIDs,
            timemoreManufacturerData: BLEAdvertisement.extractTimemoreManufacturerData(from: advertisementData),
            rssi: RSSI.intValue
        )
        delegate?.centralBackend(self, didDiscover: adv)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectAttemptedPeripherals.insert(peripheral.identifier)
        disconnectTracker.recordDidConnect(for: peripheral.identifier)
        delegate?.centralBackend(self, didConnect: peripheral.identifier)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        connectAttemptedPeripherals.remove(peripheral.identifier)
        let shouldRemove = disconnectTracker.recordDidFailToConnect(for: peripheral.identifier)
        if shouldRemove {
            retainedPeripherals[peripheral.identifier]?.clearCaches()
            retainedPeripherals.removeValue(forKey: peripheral.identifier)
        }
        let reason = error?.localizedDescription ?? "CoreBluetooth connect failed"
        delegate?.centralBackend(self, didFailToConnect: peripheral.identifier, reason: reason)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: (any Error)?
    ) {
        let decision = disconnectTracker.handleDidDisconnect(for: peripheral.identifier)
        if decision.shouldRemoveRetained {
            connectAttemptedPeripherals.remove(peripheral.identifier)
            retainedPeripherals[peripheral.identifier]?.clearCaches()
            retainedPeripherals.removeValue(forKey: peripheral.identifier)
        }
        guard decision.shouldForward else { return }
        let reason = error?.localizedDescription ?? "CoreBluetooth disconnected"
        delegate?.centralBackend(self, didDisconnect: peripheral.identifier, reason: reason)
    }
}

/// Single-owner CoreBluetooth GATT transport driver conforming to `GattTransportDriver`.
/// All state and delegate callbacks are serialized on a dedicated `DispatchQueue` and strictly
/// tagged/guarded by connection `generation` and `peripheralID`.
public final class CoreBluetoothGattDriver: NSObject, GattTransportDriver, CBPeripheralDelegate, @unchecked Sendable {
    private struct PendingOperation {
        let generation: UInt64
        let token: UInt64
        let operation: GattOperation
    }

    private let role: DeviceRole
    private let backend: any BLECentralBackend
    private let scaleAdapter: any ScaleProtocolAdapter
    private let targetServiceUUIDs: Set<String>
    private let managesCentralScanning: Bool
    private let queue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Bool>()
    private let clock: @Sendable () -> Int64
    private let traceStore: TraceStore?
    private let events: CoreBluetoothGattEvents

    private struct DeferredWriteWithoutResponse {
        let generation: UInt64
        let token: UInt64
        let endpoint: GattEndpoint
        let frame: ByteFrame
        let maxWriteLen: Int
    }

    private var activeGeneration: UInt64?
    private var highestClosedGeneration: UInt64 = 0
    private var activePeripheralID: UUID?
    private var activePeripheral: (any BLEPeripheralBackend)?
    private var awaitingConnectScan: Bool = false
    private var pending: PendingOperation?
    private var deferredWriteWithoutResponse: DeferredWriteWithoutResponse?
    private var discoveredServices: [DiscoveredGattService] = []
    private var pendingCBServices: [String: CBService] = [:]
    private var pendingCharacteristicServices: Set<String> = []
    private var collectedCBCharacteristics: [String: [DiscoveredGattCharacteristic]] = [:]

    public init(
        role: DeviceRole,
        backend: any BLECentralBackend,
        scaleAdapter: any ScaleProtocolAdapter = BookooScaleProtocolAdapter,
        targetServiceUUIDs: Set<String>? = nil,
        managesCentralScanning: Bool = true,
        queue: DispatchQueue? = nil,
        clock: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1_000) },
        traceStore: TraceStore? = nil,
        events: CoreBluetoothGattEvents = CoreBluetoothGattEvents()
    ) {
        self.role = role
        self.backend = backend
        self.scaleAdapter = scaleAdapter
        self.targetServiceUUIDs = targetServiceUUIDs.map { set in
            Set(set.compactMap(ScaleBluetoothUUID.canonical))
        } ?? Self.targetServiceUUIDs(for: role, scaleAdapter: scaleAdapter)
        self.managesCentralScanning = managesCentralScanning
        if let queue {
            self.queue = queue
        } else if let cbBackend = backend as? CoreBluetoothCentralBackend {
            self.queue = cbBackend.queue
        } else {
            self.queue = DispatchQueue(label: "io.openhoyi.bluetooth.gatt.\(role.rawValue)")
        }
        self.clock = clock
        self.traceStore = traceStore
        self.events = events
        super.init()
        self.queue.setSpecific(key: queueKey, value: true)
    }

    public static func targetServiceUUIDs(
        for role: DeviceRole,
        scaleAdapter: any ScaleProtocolAdapter
    ) -> Set<String> {
        switch role {
        case .coffee:
            return [KnownGatt.coffeeWrite.serviceUUID]
        case .scale:
            if scaleAdapter is AcaiaScaleAdapter {
                return Set([
                    AcaiaLegacyScaleProtocolAdapter.binding?.serviceUUID,
                    AcaiaPearlScaleProtocolAdapter.binding?.serviceUUID,
                ].compactMap { $0.flatMap(ScaleBluetoothUUID.canonical) })
            }
            if scaleAdapter is DiFluidScaleAdapter {
                return Set([
                    DiFluidScaleProtocolAdapter.binding?.serviceUUID,
                    DiFluidTiScaleProtocolAdapter.binding?.serviceUUID,
                ].compactMap { $0.flatMap(ScaleBluetoothUUID.canonical) })
            }
            if let rawService = scaleAdapter.binding?.serviceUUID,
               let service = ScaleBluetoothUUID.canonical(rawService) {
                return [service]
            }
            return Set(ScaleAdapterRegistry.allLive.compactMap { $0.binding?.serviceUUID }.compactMap(ScaleBluetoothUUID.canonical))
        }
    }

    public static func compactUUID(_ raw: String) -> String {
        let lower = (ScaleBluetoothUUID.canonical(raw) ?? raw).lowercased()
        if lower.hasPrefix("0000"), lower.hasSuffix("-0000-1000-8000-00805f9b34fb"), lower.count == 36 {
            let start = lower.index(lower.startIndex, offsetBy: 4)
            let end = lower.index(lower.startIndex, offsetBy: 8)
            return String(lower[start..<end])
        }
        return lower
    }

    public static func resolveUniqueCharacteristic(
        endpoint: GattEndpoint,
        in services: [DiscoveredGattService]
    ) -> DiscoveredGattCharacteristic? {
        guard let canonService = ScaleBluetoothUUID.canonical(endpoint.serviceUUID),
              let canonChar = ScaleBluetoothUUID.canonical(endpoint.characteristicUUID) else {
            return nil
        }
        let matchingServices = services.filter { ScaleBluetoothUUID.canonical($0.uuid) == canonService }
        guard matchingServices.count == 1 else { return nil }
        let matchingCharacteristics = matchingServices[0].characteristics.filter {
            ScaleBluetoothUUID.canonical($0.uuid) == canonChar
        }
        guard matchingCharacteristics.count == 1 else { return nil }
        return matchingCharacteristics[0]
    }

    /// Strict UUID uniqueness check matching `targetServiceUUIDs` and dynamic Acaia/DiFluid binders.
    /// Rejects duplicate matching services or duplicate characteristics instead of picking the first match.
    public static func validateAndFlatten(
        services: [DiscoveredGattService],
        targetServiceUUIDs: Set<String>,
        role: DeviceRole,
        scaleAdapter: any ScaleProtocolAdapter
    ) -> Result<[GattCharacteristicInfo], GattDiscoveryError> {
        var matchingServiceCounts: [String: Int] = [:]
        var matchingServices: [(uuid: String, service: DiscoveredGattService)] = []

        for service in services {
            guard let canonService = ScaleBluetoothUUID.canonical(service.uuid) else {
                return .failure(.invalidServiceUUID(service.uuid))
            }
            if targetServiceUUIDs.contains(canonService) {
                matchingServiceCounts[canonService, default: 0] += 1
                if matchingServiceCounts[canonService]! > 1 {
                    return .failure(.duplicateService(canonService))
                }
                matchingServices.append((canonService, service))
            }
        }

        guard !matchingServices.isEmpty else {
            return .failure(.missingRequiredService)
        }

        var flattened: [GattCharacteristicInfo] = []
        for (canonService, service) in matchingServices {
            var charCounts: [String: Int] = [:]
            for char in service.characteristics {
                guard let canonChar = ScaleBluetoothUUID.canonical(char.uuid) else {
                    return .failure(.invalidCharacteristicUUID(service: canonService, characteristic: char.uuid))
                }
                charCounts[canonChar, default: 0] += 1
                if charCounts[canonChar]! > 1 {
                    return .failure(.duplicateCharacteristic(service: canonService, characteristic: canonChar))
                }
                flattened.append(
                    GattCharacteristicInfo(
                        endpoint: GattEndpoint(serviceUUID: canonService, characteristicUUID: canonChar),
                        write: char.write,
                        writeWithoutResponse: char.writeWithoutResponse,
                        notify: char.notify,
                        indicate: char.indicate
                    )
                )
            }
        }

        if role == .scale {
            let scaleInfos = flattened.map(\.asScaleCharacteristicInfo)
            if scaleAdapter is AcaiaScaleAdapter {
                guard AcaiaGattBinding.resolve(scaleInfos) != nil else {
                    return .failure(.ambiguousAdapterBinding(scaleAdapter.id))
                }
            } else if let difluid = scaleAdapter as? DiFluidScaleAdapter {
                guard DiFluidGattBinding.resolve(adapter: difluid, discovered: scaleInfos) != nil else {
                    return .failure(.ambiguousAdapterBinding(scaleAdapter.id))
                }
            }
        }

        return .success(flattened)
    }

    public var currentGeneration: UInt64? {
        runSync { activeGeneration }
    }

    public var currentPeripheralID: UUID? {
        runSync { activePeripheralID }
    }

    public var isWaitingForConnectScan: Bool {
        runSync { awaitingConnectScan }
    }

    /// Waits for all already-enqueued serial-queue callbacks to finish.
    public func flushCallbacks() {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return }
        queue.sync {}
    }

    // MARK: - GattTransportDriver

    public func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        runSync {
            guard generation > highestClosedGeneration else {
                trace("ble.rejected", gen: generation, token: token, op: "connect", detail: "stale_generation")
                return .rejected(reason: "Stale generation")
            }
            guard pending == nil else {
                trace("ble.rejected", gen: generation, token: token, op: "connect", detail: "busy")
                return .rejected(reason: "Driver busy")
            }
            guard let identity = DeviceIdentity(parsing: address) else {
                trace("ble.rejected", gen: generation, token: token, op: "connect", detail: "invalid_identity")
                return .rejected(reason: "Invalid device identity")
            }
            guard identity.isUUID, let uuid = UUID(uuidString: identity.canonical) else {
                // MAC-free diagnostic: never log raw legacy MAC string.
                trace("ble.rejected", gen: generation, token: token, op: "connect", detail: "legacy_mac_unsupported")
                return .rejected(reason: "Legacy MAC address is not connectable via CoreBluetooth")
            }
            guard backend.state == .poweredOn else {
                trace("ble.rejected", gen: generation, token: token, op: "connect", detail: "state=\(backend.state.rawValue)")
                return .rejected(reason: "Bluetooth unavailable: \(backend.state.rawValue)")
            }

            resetConnectionState()
            activeGeneration = generation
            activePeripheralID = uuid
            pending = PendingOperation(generation: generation, token: token, operation: .connect(address: identity.canonical))

            if let cbBackend = backend as? CoreBluetoothCentralBackend {
                cbBackend.bindPeripheralDelegate(self, for: role)
            }

            if let existing = backend.retrievePeripherals(withIdentifiers: [uuid]).first(where: { $0.identifier == uuid }) {
                activePeripheral = existing
                awaitingConnectScan = false
                if let cbBackend = backend as? CoreBluetoothCentralBackend {
                    cbBackend.bindPeripheral(uuid, to: role)
                }
                trace("ble.connect", gen: generation, token: token, op: "connect", detail: "path=retrieve")
                backend.connect(existing)
            } else {
                awaitingConnectScan = true
                trace("ble.connect", gen: generation, token: token, op: "connect", detail: "path=live_scan")
                if managesCentralScanning {
                    backend.startScan(serviceUUIDs: nil)
                }
            }
            return .accepted
        }
    }

    public func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        runSync {
            guard isActive(generation: generation), pending == nil, let peripheral = activePeripheral else {
                trace("ble.rejected", gen: generation, token: token, op: "discover", detail: "inactive_or_busy")
                return .rejected(reason: "Inactive generation or driver busy")
            }
            discoveredServices.removeAll()
            pendingCBServices.removeAll()
            pendingCharacteristicServices.removeAll()
            collectedCBCharacteristics.removeAll()
            pending = PendingOperation(generation: generation, token: token, operation: .discover)
            trace("ble.discover", gen: generation, token: token, op: "discover")
            peripheral.discoverServices(nil)
            return .accepted
        }
    }

    public func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        runSync {
            guard isActive(generation: generation), pending == nil, let peripheral = activePeripheral else {
                trace("ble.rejected", gen: generation, token: token, op: "mtu", detail: "inactive_or_busy")
                return .rejected(reason: "Inactive generation or driver busy")
            }
            let maxWithResponse = peripheral.maximumWriteValueLength(for: .withResponse)
            let maxWithoutResponse = peripheral.maximumWriteValueLength(for: .withoutResponse)
            pending = PendingOperation(generation: generation, token: token, operation: .requestMtu(mtu))
            trace(
                "ble.mtu",
                gen: generation,
                token: token,
                op: "mtu",
                detail: "requested=\(mtu) maxWR=\(maxWithResponse) maxWNR=\(maxWithoutResponse)"
            )
            // CoreBluetooth negotiates ATT MTU automatically; report completion asynchronously on the serial queue.
            queue.async { [weak self] in
                guard let self, self.isActive(generation: generation), self.pending?.token == token else { return }
                self.pending = nil
                self.events.onComplete(generation, token, .succeeded(characteristics: []))
            }
            return .accepted
        }
    }

    public func subscribe(
        generation: UInt64,
        token: UInt64,
        endpoint: GattEndpoint,
        indication: Bool
    ) throws -> GattDriverSubmission {
        runSync {
            guard isActive(generation: generation), pending == nil, let peripheral = activePeripheral else {
                trace("ble.rejected", gen: generation, token: token, op: "subscribe", detail: "inactive_or_busy")
                return .rejected(reason: "Inactive generation or driver busy")
            }
            guard endpoint.isCanonical,
                  let characteristic = Self.resolveUniqueCharacteristic(endpoint: endpoint, in: discoveredServices) else {
                trace("ble.rejected", gen: generation, token: token, op: "subscribe", detail: "missing_or_duplicate_char")
                return .rejected(reason: "Required GATT characteristic missing or ambiguous")
            }
            let supported = indication ? characteristic.indicate : characteristic.notify
            guard supported else {
                trace("ble.rejected", gen: generation, token: token, op: "subscribe", detail: "property_mismatch")
                return .rejected(reason: "Characteristic does not support requested subscription mode")
            }
            pending = PendingOperation(
                generation: generation,
                token: token,
                operation: .subscribe(endpoint: endpoint, indication: indication)
            )
            trace(
                "ble.subscribe",
                gen: generation,
                token: token,
                op: "subscribe",
                endpoint: endpoint,
                detail: "indication=\(indication)"
            )
            peripheral.setNotifyValue(true, serviceUUID: endpoint.serviceUUID, characteristicUUID: endpoint.characteristicUUID)
            return .accepted
        }
    }

    public func write(
        generation: UInt64,
        token: UInt64,
        endpoint: GattEndpoint,
        frame: ByteFrame,
        withResponse: Bool
    ) throws -> GattDriverSubmission {
        runSync {
            guard isActive(generation: generation), pending == nil, let peripheral = activePeripheral else {
                trace("ble.rejected", gen: generation, token: token, op: "write", detail: "inactive_or_busy")
                return .rejected(reason: "Inactive generation or driver busy")
            }
            guard endpoint.isCanonical,
                  let characteristic = Self.resolveUniqueCharacteristic(endpoint: endpoint, in: discoveredServices) else {
                trace("ble.rejected", gen: generation, token: token, op: "write", detail: "missing_or_duplicate_char")
                return .rejected(reason: "Required GATT characteristic missing or ambiguous")
            }
            let propertySupported = withResponse ? characteristic.write : characteristic.writeWithoutResponse
            guard propertySupported else {
                trace("ble.rejected", gen: generation, token: token, op: "write", detail: "write_mode_unsupported")
                return .rejected(reason: "Characteristic does not support protocol-mandated write mode")
            }

            let writeType: GattWriteType = withResponse ? .withResponse : .withoutResponse
            let maxWriteLen = peripheral.maximumWriteValueLength(for: writeType)
            guard maxWriteLen > 0, frame.count <= maxWriteLen else {
                trace(
                    "ble.rejected",
                    gen: generation,
                    token: token,
                    op: "write",
                    endpoint: endpoint,
                    detail: "len=\(frame.count) maxWriteLen=\(maxWriteLen)"
                )
                return .rejected(reason: "Frame length \(frame.count) exceeds maximumWriteValueLength \(maxWriteLen)")
            }

            if !withResponse && !peripheral.canSendWriteWithoutResponse {
                // CoreBluetooth write-without-response backpressure: queue this single serial write
                // until `peripheralIsReady(toSendWriteWithoutResponse:)` fires (bounded by GattQueue op timeout).
                pending = PendingOperation(
                    generation: generation,
                    token: token,
                    operation: .write(endpoint: endpoint, frame: frame, withResponse: false)
                )
                deferredWriteWithoutResponse = DeferredWriteWithoutResponse(
                    generation: generation,
                    token: token,
                    endpoint: endpoint,
                    frame: frame,
                    maxWriteLen: maxWriteLen
                )
                trace(
                    "ble.write_deferred",
                    gen: generation,
                    token: token,
                    op: "write",
                    endpoint: endpoint,
                    detail: "wnr_buffer_full len=\(frame.count) maxWriteLen=\(maxWriteLen)"
                )
                return .accepted
            }

            let isSensitiveCoffeeAuth = role == .coffee && frame.bytes.first == 0x01
            trace(
                "ble.write",
                gen: generation,
                token: token,
                op: "write",
                endpoint: endpoint,
                detail: "len=\(frame.count) withResponse=\(withResponse) maxWriteLen=\(maxWriteLen) redacted=\(isSensitiveCoffeeAuth)"
            )

            let payload = Data(frame.bytes)
            if withResponse {
                pending = PendingOperation(
                    generation: generation,
                    token: token,
                    operation: .write(endpoint: endpoint, frame: frame, withResponse: true)
                )
                peripheral.writeValue(
                    payload,
                    serviceUUID: endpoint.serviceUUID,
                    characteristicUUID: endpoint.characteristicUUID,
                    writeType: .withResponse
                )
            } else {
                pending = PendingOperation(
                    generation: generation,
                    token: token,
                    operation: .write(endpoint: endpoint, frame: frame, withResponse: false)
                )
                peripheral.writeValue(
                    payload,
                    serviceUUID: endpoint.serviceUUID,
                    characteristicUUID: endpoint.characteristicUUID,
                    writeType: .withoutResponse
                )
                // CoreBluetooth does not fire didWriteValueFor for `.withoutResponse` writes.
                queue.async { [weak self] in
                    guard let self, self.isActive(generation: generation), self.pending?.token == token else { return }
                    self.pending = nil
                    self.events.onComplete(generation, token, .succeeded(characteristics: []))
                }
            }
            return .accepted
        }
    }

    public func disconnect(generation: UInt64) {
        runSync {
            guard activeGeneration == generation else { return }
            let peripheralID = activePeripheralID
            let wasScanning = awaitingConnectScan
            highestClosedGeneration = max(highestClosedGeneration, generation)
            resetConnectionState()
            if wasScanning && managesCentralScanning {
                backend.stopScan()
            }
            if let cbBackend = backend as? CoreBluetoothCentralBackend {
                cbBackend.bindPeripheralDelegate(nil, for: role)
            }
            if let peripheralID {
                trace("ble.disconnect", gen: generation, op: "disconnect")
                try? backend.disconnect(peripheralID: peripheralID)
            }
        }
    }

    public func close(generation: UInt64) throws {
        try runSync {
            guard activeGeneration == generation else { return }
            let peripheralID = activePeripheralID
            let wasScanning = awaitingConnectScan
            highestClosedGeneration = max(highestClosedGeneration, generation)
            resetConnectionState()
            if wasScanning && managesCentralScanning {
                backend.stopScan()
            }
            if let cbBackend = backend as? CoreBluetoothCentralBackend {
                cbBackend.bindPeripheralDelegate(nil, for: role)
            }
            if let peripheralID {
                trace("ble.close", gen: generation, op: "close")
                do {
                    try backend.disconnect(peripheralID: peripheralID)
                } catch {
                    trace("ble.close_error", gen: generation, op: "close", detail: "transport_close_failed")
                    throw error
                }
            }
        }
    }

    // MARK: - Generation-Guarded Backend Event Entrypoints

    public func handleDidDiscoverAdvertisement(generation: UInt64, advertisement: BLEAdvertisement) {
        runSync {
            guard isActive(generation: generation),
                  awaitingConnectScan,
                  advertisement.peripheralID == activePeripheralID else {
                return
            }
            guard let found = backend.retrievePeripherals(withIdentifiers: [advertisement.peripheralID]).first(where: {
                $0.identifier == advertisement.peripheralID
            }) else {
                return
            }
            awaitingConnectScan = false
            activePeripheral = found
            if managesCentralScanning {
                backend.stopScan()
            }
            if let cbBackend = backend as? CoreBluetoothCentralBackend {
                cbBackend.bindPeripheral(found.identifier, to: role)
            }
            // Invoke connect inside the same active-generation critical section to prevent racing disconnect/close.
            backend.connect(found)
        }
    }

    public func handleDidConnect(generation: UInt64, peripheralID: UUID) {
        let completion = runSync { () -> (UInt64, GattOperationResult)? in
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let current = pending,
                  case .connect = current.operation else {
                trace("ble.callback_dropped", gen: generation, op: "didConnect")
                return nil
            }
            pending = nil
            awaitingConnectScan = false
            trace("ble.connected", gen: generation, token: current.token, op: "connect")
            return (current.token, .succeeded(characteristics: []))
        }
        if let completion {
            events.onComplete(generation, completion.0, completion.1)
        }
    }

    public func handleDidFailToConnect(generation: UInt64, peripheralID: UUID, reason: String) {
        let completion = runSync { () -> (UInt64, GattOperationResult)? in
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let current = pending,
                  case .connect = current.operation else {
                trace("ble.callback_dropped", gen: generation, op: "didFailToConnect")
                return nil
            }
            pending = nil
            awaitingConnectScan = false
            trace("ble.connect_failed", gen: generation, token: current.token, op: "connect", detail: "failed")
            return (current.token, .failed(reason: reason))
        }
        if let completion {
            events.onComplete(generation, completion.0, completion.1)
        }
    }

    public func handleDidDisconnect(generation: UInt64, peripheralID: UUID, reason: String) {
        let shouldNotify = runSync { () -> Bool in
            guard isActive(generation: generation), activePeripheralID == peripheralID else {
                trace("ble.callback_dropped", gen: generation, op: "didDisconnect")
                return false
            }
            pending = nil
            awaitingConnectScan = false
            discoveredServices.removeAll()
            pendingCBServices.removeAll()
            pendingCharacteristicServices.removeAll()
            collectedCBCharacteristics.removeAll()
            trace("ble.disconnected", gen: generation, op: "disconnect")
            return true
        }
        if shouldNotify {
            events.onDisconnected(generation, reason)
        }
    }

    public func handleDidDiscoverServicesAndCharacteristics(
        generation: UInt64,
        peripheralID: UUID,
        services: [DiscoveredGattService],
        errorDescription: String? = nil
    ) {
        let completion = runSync { () -> (UInt64, GattOperationResult)? in
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let current = pending,
                  case .discover = current.operation else {
                trace("ble.callback_dropped", gen: generation, op: "didDiscover")
                return nil
            }
            pending = nil
            if let errorDescription {
                return (current.token, .failed(reason: errorDescription))
            }
            switch Self.validateAndFlatten(
                services: services,
                targetServiceUUIDs: targetServiceUUIDs,
                role: role,
                scaleAdapter: scaleAdapter
            ) {
            case .success(let infos):
                discoveredServices = services
                let summary = infos.prefix(32)
                    .map { "\(Self.compactUUID($0.endpoint.serviceUUID))/\(Self.compactUUID($0.endpoint.characteristicUUID))" }
                    .joined(separator: ",")
                trace("ble.discovered_gatt", gen: generation, token: current.token, op: "discover", detail: "count=\(infos.count) chars=\(summary)")
                return (current.token, .succeeded(characteristics: infos))
            case .failure(let error):
                trace("ble.discover_failed", gen: generation, token: current.token, op: "discover", detail: error.description)
                return (current.token, .failed(reason: error.description))
            }
        }
        if let completion {
            events.onComplete(generation, completion.0, completion.1)
        }
    }

    public func handleDidUpdateNotificationState(
        generation: UInt64,
        peripheralID: UUID,
        endpoint: GattEndpoint,
        isNotifying: Bool,
        errorDescription: String? = nil
    ) {
        let completion = runSync { () -> (UInt64, GattOperationResult)? in
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let current = pending,
                  case .subscribe(let expectedEndpoint, _) = current.operation,
                  expectedEndpoint == endpoint else {
                trace("ble.callback_dropped", gen: generation, op: "didUpdateNotificationState")
                return nil
            }
            pending = nil
            if let errorDescription {
                return (current.token, .failed(reason: errorDescription))
            }
            guard isNotifying else {
                return (current.token, .failed(reason: "Notification not enabled"))
            }
            trace("ble.subscribed", gen: generation, token: current.token, op: "subscribe", endpoint: endpoint)
            return (current.token, .succeeded(characteristics: []))
        }
        if let completion {
            events.onComplete(generation, completion.0, completion.1)
        }
    }

    public func handleDidWriteValue(
        generation: UInt64,
        peripheralID: UUID,
        endpoint: GattEndpoint,
        errorDescription: String? = nil
    ) {
        let completion = runSync { () -> (UInt64, GattOperationResult)? in
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let current = pending,
                  case .write(let expectedEndpoint, _, true) = current.operation,
                  expectedEndpoint == endpoint else {
                trace("ble.callback_dropped", gen: generation, op: "didWriteValue")
                return nil
            }
            pending = nil
            if let errorDescription {
                // Failed GATT write callback cannot prove the peripheral ignored the bytes.
                trace("ble.write_unknown", gen: generation, token: current.token, op: "write", endpoint: endpoint)
                return (current.token, .unknown(reason: "GATT write error: \(errorDescription)"))
            }
            trace("ble.write_ok", gen: generation, token: current.token, op: "write", endpoint: endpoint)
            return (current.token, .succeeded(characteristics: []))
        }
        if let completion {
            events.onComplete(generation, completion.0, completion.1)
        }
    }

    public func handleDidUpdateValue(
        generation: UInt64,
        peripheralID: UUID,
        endpoint: GattEndpoint,
        bytes: [UInt8],
        capturedAtMs: Int64? = nil
    ) {
        let shouldForward = runSync { () -> Bool in
            guard isActive(generation: generation), activePeripheralID == peripheralID else {
                trace("ble.callback_dropped", gen: generation, op: "didUpdateValue")
                return false
            }
            return true
        }
        if shouldForward {
            events.onNotification(generation, endpoint, bytes, capturedAtMs ?? clock())
        }
    }

    public func handleIsReadyToSendWriteWithoutResponse(generation: UInt64, peripheralID: UUID) {
        runSync {
            guard isActive(generation: generation),
                  activePeripheralID == peripheralID,
                  let peripheral = activePeripheral,
                  peripheral.canSendWriteWithoutResponse,
                  let deferred = deferredWriteWithoutResponse,
                  deferred.generation == generation,
                  pending?.token == deferred.token else {
                return
            }
            deferredWriteWithoutResponse = nil
            trace(
                "ble.write",
                gen: generation,
                token: deferred.token,
                op: "write",
                endpoint: deferred.endpoint,
                detail: "len=\(deferred.frame.count) withResponse=false maxWriteLen=\(deferred.maxWriteLen) redacted=false resumed=true"
            )
            peripheral.writeValue(
                Data(deferred.frame.bytes),
                serviceUUID: deferred.endpoint.serviceUUID,
                characteristicUUID: deferred.endpoint.characteristicUUID,
                writeType: .withoutResponse
            )
            queue.async { [weak self] in
                guard let self, self.isActive(generation: generation), self.pending?.token == deferred.token else { return }
                self.pending = nil
                self.events.onComplete(generation, deferred.token, .succeeded(characteristics: []))
            }
        }
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        let immediateCompletion = runSync { () -> (UInt64, UInt64, GattOperationResult)? in
            guard let generation = activeGeneration,
                  activePeripheralID == peripheral.identifier,
                  let current = pending,
                  case .discover = current.operation else {
                return nil
            }
            if let error {
                pending = nil
                return (generation, current.token, .failed(reason: error.localizedDescription))
            }

            let services = peripheral.services ?? []
            var counts: [String: Int] = [:]
            var matching: [(String, CBService)] = []
            for service in services {
                guard let canonService = ScaleBluetoothUUID.canonical(service.uuid.uuidString) else {
                    pending = nil
                    let err = GattDiscoveryError.invalidServiceUUID(service.uuid.uuidString)
                    return (generation, current.token, .failed(reason: err.description))
                }
                if targetServiceUUIDs.contains(canonService) {
                    counts[canonService, default: 0] += 1
                    if counts[canonService]! > 1 {
                        pending = nil
                        let err = GattDiscoveryError.duplicateService(canonService)
                        trace("ble.discover_failed", gen: generation, token: current.token, op: "discover", detail: err.description)
                        return (generation, current.token, .failed(reason: err.description))
                    }
                    matching.append((canonService, service))
                }
            }

            guard !matching.isEmpty else {
                pending = nil
                return (generation, current.token, .failed(reason: GattDiscoveryError.missingRequiredService.description))
            }

            pendingCBServices.removeAll()
            pendingCharacteristicServices.removeAll()
            collectedCBCharacteristics.removeAll()
            let handle = activePeripheral as? CoreBluetoothPeripheralHandle
            for (canonService, service) in matching {
                pendingCBServices[canonService] = service
                pendingCharacteristicServices.insert(canonService)
                handle?.updateUniqueService(service, canonicalUUID: canonService)
                peripheral.discoverCharacteristics(nil, for: service)
            }
            return nil
        }
        if let completion = immediateCompletion {
            events.onComplete(completion.0, completion.1, completion.2)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: (any Error)?
    ) {
        enum DiscoverCharsOutcome {
            case ignore
            case fail(UInt64, UInt64, GattOperationResult)
            case complete(UInt64, [DiscoveredGattService])
        }
        let outcome: DiscoverCharsOutcome = runSync {
            guard let generation = activeGeneration,
                  activePeripheralID == peripheral.identifier,
                  let current = pending,
                  case .discover = current.operation else {
                return .ignore
            }
            guard let canonService = ScaleBluetoothUUID.canonical(service.uuid.uuidString),
                  let expectedService = pendingCBServices[canonService],
                  expectedService === service else {
                return .ignore
            }
            if let error {
                pending = nil
                return .fail(generation, current.token, .failed(reason: error.localizedDescription))
            }

            var charCounts: [String: Int] = [:]
            var discoveredChars: [DiscoveredGattCharacteristic] = []
            let handle = activePeripheral as? CoreBluetoothPeripheralHandle
            for characteristic in service.characteristics ?? [] {
                guard let canonChar = ScaleBluetoothUUID.canonical(characteristic.uuid.uuidString) else {
                    pending = nil
                    let err = GattDiscoveryError.invalidCharacteristicUUID(service: canonService, characteristic: characteristic.uuid.uuidString)
                    return .fail(generation, current.token, .failed(reason: err.description))
                }
                charCounts[canonChar, default: 0] += 1
                if charCounts[canonChar]! > 1 {
                    pending = nil
                    let err = GattDiscoveryError.duplicateCharacteristic(service: canonService, characteristic: canonChar)
                    return .fail(generation, current.token, .failed(reason: err.description))
                }
                let props = characteristic.properties
                discoveredChars.append(
                    DiscoveredGattCharacteristic(
                        uuid: canonChar,
                        write: props.contains(.write),
                        writeWithoutResponse: props.contains(.writeWithoutResponse),
                        notify: props.contains(.notify),
                        indicate: props.contains(.indicate)
                    )
                )
                handle?.updateUniqueCharacteristic(
                    characteristic,
                    endpoint: GattEndpoint(serviceUUID: canonService, characteristicUUID: canonChar)
                )
            }

            collectedCBCharacteristics[canonService] = discoveredChars
            pendingCharacteristicServices.remove(canonService)

            guard pendingCharacteristicServices.isEmpty else { return .ignore }
            let fullServices = collectedCBCharacteristics.keys.sorted().map { svcUUID in
                DiscoveredGattService(uuid: svcUUID, characteristics: collectedCBCharacteristics[svcUUID] ?? [])
            }
            return .complete(generation, fullServices)
        }
        switch outcome {
        case .ignore:
            break
        case .fail(let generation, let token, let result):
            events.onComplete(generation, token, result)
        case .complete(let generation, let fullServices):
            handleDidDiscoverServicesAndCharacteristics(
                generation: generation,
                peripheralID: peripheral.identifier,
                services: fullServices
            )
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard let service = characteristic.service else { return }
        let endpoint = GattEndpoint(serviceUUID: service.uuid.uuidString, characteristicUUID: characteristic.uuid.uuidString)
        guard let generation = runSync({ activeGeneration }) else { return }
        handleDidUpdateNotificationState(
            generation: generation,
            peripheralID: peripheral.identifier,
            endpoint: endpoint,
            isNotifying: characteristic.isNotifying,
            errorDescription: error?.localizedDescription
        )
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard let service = characteristic.service else { return }
        let endpoint = GattEndpoint(serviceUUID: service.uuid.uuidString, characteristicUUID: characteristic.uuid.uuidString)
        guard let generation = runSync({ activeGeneration }) else { return }
        handleDidWriteValue(
            generation: generation,
            peripheralID: peripheral.identifier,
            endpoint: endpoint,
            errorDescription: error?.localizedDescription
        )
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: (any Error)?
    ) {
        guard error == nil,
              let service = characteristic.service,
              let data = characteristic.value,
              let generation = runSync({ activeGeneration }) else {
            return
        }
        let endpoint = GattEndpoint(serviceUUID: service.uuid.uuidString, characteristicUUID: characteristic.uuid.uuidString)
        handleDidUpdateValue(
            generation: generation,
            peripheralID: peripheral.identifier,
            endpoint: endpoint,
            bytes: [UInt8](data),
            capturedAtMs: clock()
        )
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard let generation = runSync({ activeGeneration }) else { return }
        handleIsReadyToSendWriteWithoutResponse(generation: generation, peripheralID: peripheral.identifier)
    }

    // MARK: - Internal Helpers

    private func isActive(generation: UInt64) -> Bool {
        activeGeneration == generation
    }

    private func resetConnectionState() {
        activeGeneration = nil
        activePeripheralID = nil
        activePeripheral = nil
        awaitingConnectScan = false
        pending = nil
        deferredWriteWithoutResponse = nil
        discoveredServices.removeAll()
        pendingCBServices.removeAll()
        pendingCharacteristicServices.removeAll()
        collectedCBCharacteristics.removeAll()
    }

    private func runSync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return try block()
        }
        return try queue.sync(execute: block)
    }

    private func trace(
        _ kind: String,
        gen: UInt64,
        token: UInt64? = nil,
        op: String,
        endpoint: GattEndpoint? = nil,
        detail: String? = nil
    ) {
        guard let traceStore else { return }
        var fields: [String: String] = [
            "role": role.rawValue,
            "gen": String(gen),
            "op": op,
        ]
        if let token {
            fields["token"] = String(token)
        }
        if let endpoint {
            fields["service"] = Self.compactUUID(endpoint.serviceUUID)
            fields["char"] = Self.compactUUID(endpoint.characteristicUUID)
        }
        if let detail {
            fields["detail"] = String(detail.prefix(256))
        }
        traceStore.record(kind: kind, fields: fields)
    }
}
