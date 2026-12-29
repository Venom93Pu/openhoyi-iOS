import HoyiProtocol

/// Single-owner serialized GATT operation queue.
/// Hooks are passed as non-escaping closures so both `GattQueue` and `DeviceSession` keep strict
/// Swift 6 actor isolation with zero retain cycles and zero reentrancy across suspension points.
final class GattQueueCore {
    static let maxPendingCount = 64
    static let validTimeoutRangeMs: ClosedRange<Int64> = 1...120_000

    struct Handlers {
        let beforeDispatch: (UInt64) -> Bool
        let onHandoff: (UInt64) -> Void
        let onDeliver: (UInt64, GattOperationResult) -> Void
    }

    private final class Pending {
        let token: UInt64
        let generation: UInt64
        let operation: GattOperation
        let timeoutMs: Int64
        let coffeeKind: CoffeeDeliveryKind?
        var handedOff: Bool = false

        init(
            token: UInt64,
            generation: UInt64,
            operation: GattOperation,
            timeoutMs: Int64,
            coffeeKind: CoffeeDeliveryKind?
        ) {
            self.token = token
            self.generation = generation
            self.operation = operation
            self.timeoutMs = timeoutMs
            self.coffeeKind = coffeeKind
        }
    }

    private let driver: any GattTransportDriver
    private let clock: @Sendable () -> Int64
    private var coffeeDelivery: CoffeeDeliveryProjection?

    private var pending: [Pending] = []
    private var current: Pending?
    private var deadline: Int64 = 0
    private var serial: UInt64 = 0
    private var opening: Bool = false

    private(set) var generation: UInt64 = 0
    private(set) var active: Bool = false
    private(set) var transportCloseFailure: (any Error)?

    var inFlight: Bool { current != nil }
    var pendingCount: Int { pending.count }
    var currentToken: UInt64? { current?.token }
    var settingsRefreshInFlight: Bool { current?.coffeeKind == .settingsRefresh }

    init(driver: any GattTransportDriver, clock: @escaping @Sendable () -> Int64) {
        self.driver = driver
        self.clock = clock
    }

    func enableCoffeeDelivery() {
        coffeeDelivery = CoffeeDeliveryProjection()
    }

    func coffeeDeliveries() -> [CoffeeDelivery] {
        coffeeDelivery?.read(generation: generation) ?? []
    }

    func open(onDeliver: (UInt64, GattOperationResult) -> Void) throws -> UInt64 {
        precondition(!opening, "reentrant queue open")
        if let closeError = transportCloseFailure {
            throw SessionError.transportCloseUncertain("transport close uncertain; owner cannot reconnect: \(closeError)")
        }
        opening = true
        defer { opening = false }

        disconnect(reason: "replaced", onDeliver: onDeliver)
        if let closeError = transportCloseFailure {
            throw SessionError.transportCloseUncertain("transport close uncertain; owner cannot reconnect: \(closeError)")
        }
        generation &+= 1
        active = true
        return generation
    }

    enum EnqueueOutcome {
        case accepted(token: UInt64)
        case immediate(GattOperationResult)
    }

    func enqueue(
        _ operation: GattOperation,
        timeoutMs: Int64,
        priority: GattOperationPriority = .normal,
        coffeeKind: CoffeeDeliveryKind? = nil,
        onRegistered: (UInt64) -> Void = { _ in },
        handlers: Handlers,
        onInvalidated: (String) -> Void
    ) -> EnqueueOutcome {
        guard Self.validTimeoutRangeMs.contains(timeoutMs) else {
            return .immediate(.rejectedBeforeDispatch(reason: "timeout \(timeoutMs)ms outside 1..120000ms"))
        }
        guard active else {
            return .immediate(.cancelled(reason: "not connected"))
        }
        if pending.count >= Self.maxPendingCount && priority == .normal {
            return .immediate(.failed(reason: "queue full"))
        }

        serial &+= 1
        let item = Pending(
            token: serial,
            generation: generation,
            operation: operation,
            timeoutMs: timeoutMs,
            coffeeKind: coffeeKind
        )
        onRegistered(item.token)
        let displaced: Pending?
        if pending.count >= Self.maxPendingCount {
            displaced = pending.removeLast()
        } else {
            displaced = nil
        }

        if priority == .urgent {
            pending.insert(item, at: 0)
        } else {
            pending.append(item)
        }
        record(item, phase: .queued)
        if let displaced {
            deliver(displaced, result: .cancelled(reason: "displaced by urgent stop"), onDeliver: handlers.onDeliver)
        }
        pump(handlers: handlers, onInvalidated: onInvalidated)
        return .accepted(token: item.token)
    }

    func cancelPending(
        where predicate: (GattOperation) -> Bool,
        onDeliver: (UInt64, GattOperationResult) -> Void
    ) {
        var kept: [Pending] = []
        var cancelled: [Pending] = []
        kept.reserveCapacity(pending.count)
        for item in pending {
            if predicate(item.operation) {
                cancelled.append(item)
            } else {
                kept.append(item)
            }
        }
        pending = kept
        for item in cancelled {
            deliver(item, result: .cancelled(reason: "superseded"), onDeliver: onDeliver)
        }
    }

    func complete(
        generation: UInt64,
        token: UInt64,
        result: GattOperationResult,
        handlers: Handlers,
        onInvalidated: (String) -> Void
    ) {
        guard active, self.generation == generation, let item = current, item.token == token else {
            return
        }
        current = nil
        record(item, phase: result.isSuccess ? .transportCallbackOk : .outcomeUnknown)
        handlers.onDeliver(item.token, result)
        pump(handlers: handlers, onInvalidated: onInvalidated)
    }

    func tick(handlers: Handlers, onInvalidated: (String) -> Void) {
        if active && current != nil && clock() >= deadline {
            invalidateOwner(
                reason: "operation timeout",
                ownerGeneration: generation,
                onDeliver: handlers.onDeliver,
                onInvalidated: onInvalidated
            )
        }
    }

    func disconnect(reason: String, onDeliver: (UInt64, GattOperationResult) -> Void) {
        guard active else { return }
        active = false
        let running = current
        current = nil
        let waiting = pending
        pending.removeAll()

        driver.disconnect(generation: generation)
        do {
            try driver.close(generation: generation)
        } catch {
            if transportCloseFailure == nil {
                transportCloseFailure = error
            }
        }

        if let running {
            deliver(running, result: .unknown(reason: reason), onDeliver: onDeliver)
        }
        for item in waiting {
            deliver(item, result: .cancelled(reason: reason), onDeliver: onDeliver)
        }
    }

    private func pump(handlers: Handlers, onInvalidated: (String) -> Void) {
        while active && current == nil && !pending.isEmpty {
            let item = pending.removeFirst()
            current = item
            let (sum, overflow) = clock().addingReportingOverflow(item.timeoutMs)
            deadline = overflow ? Int64.max : sum

            let permitted = handlers.beforeDispatch(item.token)
            guard current === item else { return }
            if !permitted {
                current = nil
                deliver(
                    item,
                    result: .rejectedBeforeDispatch(reason: "pre-dispatch guard rejected operation"),
                    onDeliver: handlers.onDeliver
                )
                continue
            }

            let executionGeneration = generation
            handlers.onHandoff(item.token)
            guard current === item && generation == executionGeneration && active else { return }

            item.handedOff = true
            record(item, phase: .driverHandoff)

            let submission: GattDriverSubmission
            do {
                submission = try driver.execute(
                    generation: executionGeneration,
                    token: item.token,
                    operation: item.operation
                )
            } catch {
                guard generation == executionGeneration && active else { return }
                invalidateOwner(
                    reason: "transport execution exception",
                    ownerGeneration: executionGeneration,
                    onDeliver: handlers.onDeliver,
                    onInvalidated: onInvalidated
                )
                return
            }

            switch submission {
            case .accepted:
                return
            case .rejected(let reason):
                guard current === item else { return }
                current = nil
                deliver(
                    item,
                    result: .failed(reason: "transport rejected operation: \(reason)"),
                    onDeliver: handlers.onDeliver
                )
                continue
            }
        }
    }

    private func invalidateOwner(
        reason: String,
        ownerGeneration: UInt64,
        onDeliver: (UInt64, GattOperationResult) -> Void,
        onInvalidated: (String) -> Void
    ) {
        guard generation == ownerGeneration else { return }
        disconnect(reason: reason, onDeliver: onDeliver)
        if generation == ownerGeneration {
            onInvalidated(reason)
        }
    }

    private func record(_ item: Pending, phase: CoffeeDeliveryPhase) {
        guard let kind = item.coffeeKind else { return }
        coffeeDelivery?.record(CoffeeDelivery(
            generation: item.generation,
            operationId: item.token,
            kind: kind,
            phase: phase
        ))
    }

    private func deliver(
        _ item: Pending,
        result: GattOperationResult,
        onDeliver: (UInt64, GattOperationResult) -> Void
    ) {
        let phase: CoffeeDeliveryPhase
        if item.handedOff, case .unknown = result {
            phase = .outcomeUnknown
        } else {
            phase = .notSent
        }
        record(item, phase: phase)
        onDeliver(item.token, result)
    }
}

/// Actor-isolated serialized GATT queue (capacity 64, single in-flight, urgent preemption, zero write auto-retries).
public actor GattQueue {
    private struct Entry {
        let beforeDispatch: @Sendable () -> Bool
        let callback: @Sendable (GattOperationResult) -> Void
    }

    private let core: GattQueueCore
    private let invalidated: @Sendable (String) -> Void
    private var entries: [UInt64: Entry] = [:]

    public init(
        driver: any GattTransportDriver,
        clock: @escaping @Sendable () -> Int64,
        invalidated: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.core = GattQueueCore(driver: driver, clock: clock)
        self.invalidated = invalidated
    }

    public var generation: UInt64 { core.generation }
    public var active: Bool { core.active }
    public var inFlight: Bool { core.inFlight }
    public var pendingCount: Int { core.pendingCount }
    public var hasTransportCloseFailure: Bool { core.transportCloseFailure != nil }

    public func open() throws -> UInt64 {
        try core.open { token, result in
            deliver(token: token, result: result)
        }
    }

    @discardableResult
    public func enqueue(
        _ operation: GattOperation,
        timeoutMs: Int64 = 5_000,
        priority: GattOperationPriority = .normal,
        beforeDispatch: @escaping @Sendable () -> Bool = { true },
        callback: @escaping @Sendable (GattOperationResult) -> Void
    ) -> UInt64? {
        let staged = Entry(beforeDispatch: beforeDispatch, callback: callback)
        let outcome = core.enqueue(
            operation,
            timeoutMs: timeoutMs,
            priority: priority,
            onRegistered: { token in
                entries[token] = staged
            },
            handlers: makeHandlers(),
            onInvalidated: invalidated
        )
        switch outcome {
        case .accepted(let token):
            return token
        case .immediate(let result):
            callback(result)
            return nil
        }
    }

    public func enqueue(
        _ operation: GattOperation,
        timeoutMs: Int64 = 5_000,
        priority: GattOperationPriority = .normal,
        beforeDispatch: @escaping @Sendable () -> Bool = { true }
    ) async -> GattOperationResult {
        await withCheckedContinuation { continuation in
            _ = enqueue(
                operation,
                timeoutMs: timeoutMs,
                priority: priority,
                beforeDispatch: beforeDispatch
            ) { result in
                continuation.resume(returning: result)
            }
        }
    }

    public func cancelPending(where predicate: (GattOperation) -> Bool) {
        core.cancelPending(where: predicate) { token, result in
            deliver(token: token, result: result)
        }
    }

    public func complete(generation: UInt64, token: UInt64, result: GattOperationResult) {
        core.complete(
            generation: generation,
            token: token,
            result: result,
            handlers: makeHandlers(),
            onInvalidated: invalidated
        )
    }

    public func tick() {
        core.tick(
            handlers: makeHandlers(),
            onInvalidated: invalidated
        )
    }

    public func disconnect(reason: String) {
        core.disconnect(reason: reason) { token, result in
            deliver(token: token, result: result)
        }
    }

    private func makeHandlers() -> GattQueueCore.Handlers {
        GattQueueCore.Handlers(
            beforeDispatch: { token in
                guard let entry = self.entries[token] else { return false }
                return entry.beforeDispatch()
            },
            onHandoff: { _ in },
            onDeliver: { token, result in
                self.entries.removeValue(forKey: token)?.callback(result)
            }
        )
    }

    private func deliver(token: UInt64, result: GattOperationResult) {
        entries.removeValue(forKey: token)?.callback(result)
    }
}
