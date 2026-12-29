import Foundation
import HoyiProtocol
import HoyiSession

/// Monotonic `(generation, token)` remapping bridge between one or more sequential
/// `DeviceSession` instances and `CoreBluetoothGattDriver` owners attached to `CentralManagerCoordinator`.
///
/// Even when a new `DeviceSession` is constructed (for example when switching scale protocol adapters)
/// and its internal `GattQueueCore` starts again at `generation = 1`, this bridge guarantees that every
/// call entering CoreBluetooth carries a strictly increasing transport `generation` and `token`,
/// while dropping stale callbacks from superseded generations.
public final class MonotonicGattDriverBridge: GattTransportDriver, @unchecked Sendable {
    public typealias DriverFactory = @Sendable (CoreBluetoothGattEvents) -> any GattTransportDriver

    private let lock = NSLock()
    private let driverFactory: DriverFactory
    private var nextDriverGeneration: UInt64 = 0
    private var nextDriverToken: UInt64 = 0

    private var activeSession: SessionTarget?
    private var currentDriver: (any GattTransportDriver)?
    private var currentDriverGeneration: UInt64?
    private var sessionToDriverGeneration: [UInt64: UInt64] = [:]
    private var driverToSessionGeneration: [UInt64: UInt64] = [:]
    private var driverToSessionToken: [UInt64: (driverGeneration: UInt64, sessionToken: UInt64)] = [:]

    private struct SessionTarget: Sendable {
        let onComplete: @Sendable (UInt64, UInt64, GattOperationResult) -> Void
        let onDisconnected: @Sendable (UInt64, String) -> Void
        let onNotification: @Sendable (UInt64, GattEndpoint, [UInt8], Int64) -> Void
    }

    public init(driverFactory: @escaping DriverFactory) {
        self.driverFactory = driverFactory
    }

    /// Binds a `DeviceSession` to this monotonic bridge and returns the live underlying transport driver
    /// configured with FIFO event delivery back into the session (with remapped generation/token).
    @discardableResult
    public func rebind(
        to session: DeviceSession,
        driverFactory overrideFactory: DriverFactory? = nil
    ) -> any GattTransportDriver {
        let target = makeTarget(for: session)
        let events = makeEvents()
        let nextDriver = (overrideFactory ?? driverFactory)(events)
        let previous: (driver: any GattTransportDriver, generation: UInt64)?

        lock.lock()
        if let oldDriver = currentDriver, let oldGen = currentDriverGeneration {
            previous = (oldDriver, oldGen)
        } else {
            previous = nil
        }
        activeSession = target
        currentDriver = nextDriver
        currentDriverGeneration = nil
        sessionToDriverGeneration.removeAll()
        driverToSessionGeneration.removeAll()
        driverToSessionToken.removeAll()
        lock.unlock()

        if let previous {
            try? previous.driver.close(generation: previous.generation)
        }
        return nextDriver
    }

    /// Rebinds to a callback-driven target (primarily for unit tests exercising generation/token remapping).
    @discardableResult
    public func rebind(
        onComplete: @escaping @Sendable (UInt64, UInt64, GattOperationResult) -> Void,
        onDisconnected: @escaping @Sendable (UInt64, String) -> Void,
        onNotification: @escaping @Sendable (UInt64, GattEndpoint, [UInt8], Int64) -> Void
    ) -> any GattTransportDriver {
        let target = SessionTarget(
            onComplete: onComplete,
            onDisconnected: onDisconnected,
            onNotification: onNotification
        )
        let events = makeEvents()
        let nextDriver = driverFactory(events)
        let previous: (driver: any GattTransportDriver, generation: UInt64)?

        lock.lock()
        if let oldDriver = currentDriver, let oldGen = currentDriverGeneration {
            previous = (oldDriver, oldGen)
        } else {
            previous = nil
        }
        activeSession = target
        currentDriver = nextDriver
        currentDriverGeneration = nil
        sessionToDriverGeneration.removeAll()
        driverToSessionGeneration.removeAll()
        driverToSessionToken.removeAll()
        lock.unlock()

        if let previous {
            try? previous.driver.close(generation: previous.generation)
        }
        return nextDriver
    }

    public var activeTransportDriver: (any GattTransportDriver)? {
        lock.withLock { currentDriver }
    }

    public var activeTransportGeneration: UInt64? {
        lock.withLock { currentDriverGeneration }
    }

    public var highestIssuedGeneration: UInt64 {
        lock.withLock { nextDriverGeneration }
    }

    public var highestIssuedToken: UInt64 {
        lock.withLock { nextDriverToken }
    }

    // MARK: - GattTransportDriver

    public func connect(generation: UInt64, token: UInt64, address: String) throws -> GattDriverSubmission {
        let resolved: (driver: any GattTransportDriver, driverGen: UInt64, driverToken: UInt64)
        lock.lock()
        guard let driver = currentDriver else {
            lock.unlock()
            return .rejected(reason: "Transport driver not bound")
        }
        nextDriverGeneration &+= 1
        nextDriverToken &+= 1
        let driverGen = nextDriverGeneration
        let driverToken = nextDriverToken
        currentDriverGeneration = driverGen
        sessionToDriverGeneration[generation] = driverGen
        driverToSessionGeneration[driverGen] = generation
        driverToSessionToken[driverToken] = (driverGen, token)
        resolved = (driver, driverGen, driverToken)
        lock.unlock()

        let submission = try resolved.driver.connect(
            generation: resolved.driverGen,
            token: resolved.driverToken,
            address: address
        )
        if case .rejected = submission {
            lock.withLock {
                driverToSessionToken.removeValue(forKey: resolved.driverToken)
                if sessionToDriverGeneration[generation] == resolved.driverGen {
                    sessionToDriverGeneration.removeValue(forKey: generation)
                }
                driverToSessionGeneration.removeValue(forKey: resolved.driverGen)
                if currentDriverGeneration == resolved.driverGen {
                    currentDriverGeneration = nil
                }
            }
        }
        return submission
    }

    public func discover(generation: UInt64, token: UInt64) throws -> GattDriverSubmission {
        guard let mapped = allocateToken(for: generation, sessionToken: token) else {
            return .rejected(reason: "Inactive generation")
        }
        return try mapped.driver.discover(generation: mapped.driverGen, token: mapped.driverToken)
    }

    public func requestMtu(generation: UInt64, token: UInt64, mtu: Int) throws -> GattDriverSubmission {
        guard let mapped = allocateToken(for: generation, sessionToken: token) else {
            return .rejected(reason: "Inactive generation")
        }
        return try mapped.driver.requestMtu(generation: mapped.driverGen, token: mapped.driverToken, mtu: mtu)
    }

    public func subscribe(
        generation: UInt64,
        token: UInt64,
        endpoint: GattEndpoint,
        indication: Bool
    ) throws -> GattDriverSubmission {
        guard let mapped = allocateToken(for: generation, sessionToken: token) else {
            return .rejected(reason: "Inactive generation")
        }
        return try mapped.driver.subscribe(
            generation: mapped.driverGen,
            token: mapped.driverToken,
            endpoint: endpoint,
            indication: indication
        )
    }

    public func write(
        generation: UInt64,
        token: UInt64,
        endpoint: GattEndpoint,
        frame: ByteFrame,
        withResponse: Bool
    ) throws -> GattDriverSubmission {
        guard let mapped = allocateToken(for: generation, sessionToken: token) else {
            return .rejected(reason: "Inactive generation")
        }
        return try mapped.driver.write(
            generation: mapped.driverGen,
            token: mapped.driverToken,
            endpoint: endpoint,
            frame: frame,
            withResponse: withResponse
        )
    }

    public func disconnect(generation: UInt64) {
        let resolved: (driver: any GattTransportDriver, driverGen: UInt64)? = lock.withLock {
            guard let driver = currentDriver, let driverGen = sessionToDriverGeneration[generation] else {
                return nil
            }
            return (driver, driverGen)
        }
        guard let resolved else { return }
        resolved.driver.disconnect(generation: resolved.driverGen)
    }

    public func close(generation: UInt64) throws {
        let resolved: (driver: any GattTransportDriver, driverGen: UInt64)? = lock.withLock {
            guard let driver = currentDriver, let driverGen = sessionToDriverGeneration.removeValue(forKey: generation) else {
                return nil
            }
            driverToSessionGeneration.removeValue(forKey: driverGen)
            driverToSessionToken = driverToSessionToken.filter { $0.value.driverGeneration != driverGen }
            if currentDriverGeneration == driverGen {
                currentDriverGeneration = nil
            }
            return (driver, driverGen)
        }
        guard let resolved else { return }
        try resolved.driver.close(generation: resolved.driverGen)
    }

    // MARK: - Internal helpers

    private func allocateToken(
        for sessionGeneration: UInt64,
        sessionToken: UInt64
    ) -> (driver: any GattTransportDriver, driverGen: UInt64, driverToken: UInt64)? {
        lock.withLock {
            guard let driver = currentDriver,
                  let driverGen = sessionToDriverGeneration[sessionGeneration] else {
                return nil
            }
            nextDriverToken &+= 1
            let driverToken = nextDriverToken
            driverToSessionToken[driverToken] = (driverGen, sessionToken)
            return (driver, driverGen, driverToken)
        }
    }

    private func makeEvents() -> CoreBluetoothGattEvents {
        CoreBluetoothGattEvents(
            onComplete: { [weak self] driverGen, driverToken, result in
                guard let self else { return }
                let mapped: (SessionTarget, UInt64, UInt64)? = self.lock.withLock {
                    guard let target = self.activeSession,
                          let sessionGen = self.driverToSessionGeneration[driverGen],
                          let entry = self.driverToSessionToken.removeValue(forKey: driverToken),
                          entry.driverGeneration == driverGen else {
                        return nil
                    }
                    return (target, sessionGen, entry.sessionToken)
                }
                if let mapped {
                    mapped.0.onComplete(mapped.1, mapped.2, result)
                }
            },
            onDisconnected: { [weak self] driverGen, reason in
                guard let self else { return }
                let mapped: (SessionTarget, UInt64)? = self.lock.withLock {
                    guard let target = self.activeSession,
                          let sessionGen = self.driverToSessionGeneration[driverGen] else {
                        return nil
                    }
                    return (target, sessionGen)
                }
                if let mapped {
                    mapped.0.onDisconnected(mapped.1, reason)
                }
            },
            onNotification: { [weak self] driverGen, endpoint, bytes, capturedAtMs in
                guard let self else { return }
                let mapped: (SessionTarget, UInt64)? = self.lock.withLock {
                    guard let target = self.activeSession,
                          let sessionGen = self.driverToSessionGeneration[driverGen] else {
                        return nil
                    }
                    return (target, sessionGen)
                }
                if let mapped {
                    mapped.0.onNotification(mapped.1, endpoint, bytes, capturedAtMs)
                }
            }
        )
    }

    private func makeTarget(for session: DeviceSession) -> SessionTarget {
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
        return SessionTarget(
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
