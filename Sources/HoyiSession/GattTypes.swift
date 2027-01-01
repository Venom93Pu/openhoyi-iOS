import HoyiProtocol

/// Unified Swift concurrency isolation domain for synchronous session state machines
/// (`DeviceSession`, `CoffeeSessionControl`, `ScaleSessionControl`, `ExtractionController`),
/// eliminating cross-actor `await` reentrancy gaps between admission checks, `beforeDispatch`
/// dequeue guards, and transport handoff.
@globalActor
public actor HoyiSessionActor {
    public static let shared = HoyiSessionActor()
}

public enum DeviceRole: String, Equatable, Hashable, Sendable {
    case coffee
    case scale
}

public enum DeviceState: String, Equatable, Hashable, Sendable {
    case disconnected
    case connecting
    case discovering
    case subscribing
    case initializing
    case synchronizing
    case ready
    case unsupported
    case failed
}

/// Display-only classification of why a coffee session entered `.failed`. Never grants control permission.
public enum CoffeeSessionFailure: String, Equatable, Hashable, Sendable {
    case connect
    case auth
    case protocolTimeout
    case other
}

public enum SessionError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidArgument(String)
    case transportCloseUncertain(String)

    public var description: String {
        switch self {
        case .invalidArgument(let message): return message
        case .transportCloseUncertain(let message): return message
        }
    }
}

public struct GattEndpoint: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let serviceUUID: String
    public let characteristicUUID: String

    public init(serviceUUID: String, characteristicUUID: String) {
        self.serviceUUID = ScaleBluetoothUUID.canonical(serviceUUID) ?? serviceUUID
        self.characteristicUUID = ScaleBluetoothUUID.canonical(characteristicUUID) ?? characteristicUUID
    }

    public var isCanonical: Bool {
        ScaleBluetoothUUID.canonical(serviceUUID) != nil
            && ScaleBluetoothUUID.canonical(characteristicUUID) != nil
    }

    public var description: String {
        "\(serviceUUID)/\(characteristicUUID)"
    }
}

public enum KnownGatt {
    public static let coffeeWrite = GattEndpoint(
        serviceUUID: "55535343-fe7d-4ae5-8fa9-9fafd205e455",
        characteristicUUID: "49535343-8841-43f4-a8d4-ecbe34729bb3"
    )
    public static let coffeeNotify = GattEndpoint(
        serviceUUID: "55535343-fe7d-4ae5-8fa9-9fafd205e455",
        characteristicUUID: "49535343-1e4d-4bd9-ba61-23c647249616"
    )
    public static let bookooWrite = GattEndpoint(
        serviceUUID: "00000ffe-0000-1000-8000-00805f9b34fb",
        characteristicUUID: "0000ff12-0000-1000-8000-00805f9b34fb"
    )
    public static let bookooNotify = GattEndpoint(
        serviceUUID: "00000ffe-0000-1000-8000-00805f9b34fb",
        characteristicUUID: "0000ff11-0000-1000-8000-00805f9b34fb"
    )
}

public struct GattCharacteristicInfo: Equatable, Hashable, Sendable {
    public let endpoint: GattEndpoint
    public let write: Bool
    public let writeWithoutResponse: Bool
    public let notify: Bool
    public let indicate: Bool

    public init(
        endpoint: GattEndpoint,
        write: Bool,
        writeWithoutResponse: Bool,
        notify: Bool,
        indicate: Bool
    ) {
        self.endpoint = endpoint
        self.write = write
        self.writeWithoutResponse = writeWithoutResponse
        self.notify = notify
        self.indicate = indicate
    }

    public init(from scaleInfo: ScaleCharacteristicInfo) {
        self.endpoint = GattEndpoint(
            serviceUUID: scaleInfo.serviceUUID,
            characteristicUUID: scaleInfo.characteristicUUID
        )
        self.write = scaleInfo.write
        self.writeWithoutResponse = scaleInfo.writeWithoutResponse
        self.notify = scaleInfo.notify
        self.indicate = scaleInfo.indicate
    }

    public var asScaleCharacteristicInfo: ScaleCharacteristicInfo {
        ScaleCharacteristicInfo(
            serviceUUID: endpoint.serviceUUID,
            characteristicUUID: endpoint.characteristicUUID,
            write: write,
            writeWithoutResponse: writeWithoutResponse,
            notify: notify,
            indicate: indicate
        )
    }
}

public enum GattOperation: Equatable, Sendable, CustomStringConvertible {
    case connect(address: String)
    case discover
    case requestMtu(Int)
    case subscribe(endpoint: GattEndpoint, indication: Bool = false)
    case write(endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool = true)

    public var description: String {
        switch self {
        case .connect(let address):
            return "connect(address=\(address))"
        case .discover:
            return "discover"
        case .requestMtu(let mtu):
            return "requestMtu(\(mtu))"
        case .subscribe(let endpoint, let indication):
            return "subscribe(endpoint=\(endpoint), indication=\(indication))"
        case .write(let endpoint, let frame, let withResponse):
            return "write(endpoint=\(endpoint), length=\(frame.count), withResponse=\(withResponse))"
        }
    }
}

public enum GattOperationPriority: Equatable, Hashable, Sendable {
    case normal
    case urgent
}

public enum GattOperationResult: Equatable, Sendable {
    case succeeded(characteristics: [GattCharacteristicInfo] = [])
    case rejectedBeforeDispatch(reason: String)
    case failed(reason: String)
    case unknown(reason: String)
    case cancelled(reason: String)

    public var isSuccess: Bool {
        if case .succeeded = self { return true }
        return false
    }
}

/// A failed GATT write callback cannot prove the peripheral ignored the bytes.
public enum GattCallbackResult {
    public static func fromStatus(
        operation: GattOperation,
        status: Int,
        characteristics: [GattCharacteristicInfo] = []
    ) -> GattOperationResult {
        if status == 0 {
            return .succeeded(characteristics: characteristics)
        }
        if case .write = operation {
            return .unknown(reason: "GATT write status \(status)")
        }
        return .failed(reason: "GATT status \(status)")
    }
}

public enum GattDriverSubmission: Equatable, Sendable {
    /// Operation was definitely not submitted to transport.
    case rejected(reason: String)
    /// Operation crossed the transport handoff boundary; result arrives via callback tagged with `generation`.
    case accepted
}

/// Transport driver belonging to a single connection owner. Every callback must carry the originating `generation`.
public protocol GattTransportDriver: Sendable {
    func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission
    func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission
    func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission
    func subscribe(generation: UInt64, token: UInt64, endpoint: GattEndpoint, indication: Bool) throws -> GattDriverSubmission
    func write(generation: UInt64, token: UInt64, endpoint: GattEndpoint, frame: ByteFrame, withResponse: Bool) throws -> GattDriverSubmission
    func disconnect(generation: UInt64)
    func close(generation: UInt64) throws
}

extension GattTransportDriver {
    public func execute(generation: UInt64, token: UInt64, operation: GattOperation) throws -> GattDriverSubmission {
        switch operation {
        case .connect(let address):
            return try connect(generation: generation, token: token, address: address)
        case .discover:
            return try discover(generation: generation, token: token)
        case .requestMtu(let mtu):
            return try requestMtu(generation: generation, token: token, mtu: mtu)
        case .subscribe(let endpoint, let indication):
            return try subscribe(generation: generation, token: token, endpoint: endpoint, indication: indication)
        case .write(let endpoint, let frame, let withResponse):
            return try write(generation: generation, token: token, endpoint: endpoint, frame: frame, withResponse: withResponse)
        }
    }
}

public final class CoffeeAuthentication: Sendable, CustomStringConvertible {
    public let time: WallClockDateTime
    private let password: String

    public init(time: WallClockDateTime, password: String) {
        self.time = time
        self.password = password
    }

    public func encode() throws -> EncodedCommand {
        try CoffeeCommands.authenticate(at: time, password: password)
    }

    public func encode(at currentTime: WallClockDateTime) throws -> EncodedCommand {
        try CoffeeCommands.authenticate(at: currentTime, password: password)
    }

    public func atTime(_ currentTime: WallClockDateTime) -> CoffeeAuthentication {
        CoffeeAuthentication(time: currentTime, password: password)
    }

    public var description: String {
        "CoffeeAuthentication([REDACTED])"
    }
}

public enum CoffeeDeliveryKind: String, Equatable, Hashable, Sendable {
    case authenticate
    case initialSettingsSync
    case start
    case hotSwitch
    case stop
    case setting
    case boiler
    case cupReset
    case scheduleFirst
    case scheduleSecond
    case sleep
    case preheat
    case preheatCancel
    case storedRecipe
    case settingsRefresh
}

/// Transport evidence only. `.transportCallbackOk` never proves the machine applied the command.
public enum CoffeeDeliveryPhase: String, Equatable, Hashable, Sendable {
    case queued
    case driverHandoff
    case transportCallbackOk
    case notSent
    case outcomeUnknown
}

public struct CoffeeDelivery: Equatable, Hashable, Sendable {
    public let generation: UInt64
    public let operationId: UInt64
    public let kind: CoffeeDeliveryKind
    public let phase: CoffeeDeliveryPhase

    public init(generation: UInt64, operationId: UInt64, kind: CoffeeDeliveryKind, phase: CoffeeDeliveryPhase) {
        self.generation = generation
        self.operationId = operationId
        self.kind = kind
        self.phase = phase
    }
}

final class CoffeeDeliveryProjection {
    private var currentGeneration: UInt64?
    private var latest: [CoffeeDeliveryKind: CoffeeDelivery] = [:]

    func record(_ delivery: CoffeeDelivery) {
        if let currentGeneration, delivery.generation < currentGeneration {
            return
        }
        if currentGeneration != delivery.generation {
            currentGeneration = delivery.generation
            latest.removeAll()
        }
        if let existing = latest[delivery.kind], delivery.operationId < existing.operationId {
            return
        }
        latest[delivery.kind] = delivery
    }

    func read(generation: UInt64) -> [CoffeeDelivery] {
        guard currentGeneration == generation else { return [] }
        return latest.values.sorted { $0.operationId < $1.operationId }
    }
}
