import Foundation
@preconcurrency import Network

/// Transport abstraction for an already-upgraded SSE stream so `OpenMcpSseHub` works
/// natively on Apple `Network.framework` `NWConnection` and deterministically in unit tests.
public protocol OpenMcpSseTransport: Sendable {
    func send(_ data: Data) async -> Bool
    func startEOFWatcher(onEOF: @escaping @Sendable () -> Void)
    func close()
}

private final class SseOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var triggered = false

    func claim() -> Bool {
        lock.withLock {
            if triggered { return false }
            triggered = true
            return true
        }
    }
}

/// Native `Network.framework` `NWConnection` SSE transport with passive `receive` EOF detection.
public final class NWConnectionSseTransport: OpenMcpSseTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let closedGate = SseOnceGate()
    private let sendTimeoutMs: Int64

    public init(
        connection: NWConnection,
        queue: DispatchQueue = DispatchQueue(label: "io.openhoyi.network.sse.io", attributes: .concurrent),
        sendTimeoutMs: Int64 = 5_000
    ) {
        self.connection = connection
        self.queue = queue
        self.sendTimeoutMs = max(100, sendTimeoutMs)
    }

    public func send(_ data: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = SseOnceGate()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(sendTimeoutMs)))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    continuation.resume(returning: false)
                }
            }
            timer.resume()

            connection.send(
                content: data,
                contentContext: .defaultMessage,
                isComplete: false,
                completion: .contentProcessed { error in
                    timer.cancel()
                    if once.claim() {
                        continuation.resume(returning: error == nil)
                    }
                }
            )
        }
    }

    public func startEOFWatcher(onEOF: @escaping @Sendable () -> Void) {
        let eofOnce = SseOnceGate()
        let fireEOF: @Sendable () -> Void = {
            if eofOnce.claim() {
                onEOF()
            }
        }

        connection.stateUpdateHandler = { state in
            switch state {
            case .failed, .cancelled:
                fireEOF()
            default:
                break
            }
        }

        schedulePassiveReceive(fireEOF: fireEOF)
    }

    private func schedulePassiveReceive(fireEOF: @escaping @Sendable () -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64) { [weak self] _, _, isComplete, error in
            if isComplete || error != nil {
                fireEOF()
                return
            }
            self?.schedulePassiveReceive(fireEOF: fireEOF)
        }
    }

    public func close() {
        if closedGate.claim() {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
    }
}

// MARK: - Per-Connection Bounded Queue

private struct SseFrame: Sendable {
    let data: Data
    let isTelemetry: Bool
}

private enum SseEnqueueOutcome: Sendable {
    case enqueued
    case overflowDisconnect
    case closed
}

/// Lock-protected bounded queue per SSE connection allowing synchronous non-blocking enqueue
/// with telemetry/keepalive drop-oldest backpressure and business-event overflow disconnect.
private final class SseConnectionBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private let capacity: Int
    private var frames: [SseFrame] = []
    private var closed = false
    private var waiter: CheckedContinuation<SseFrame?, Never>?

    init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.frames.reserveCapacity(min(self.capacity, 64))
    }

    func enqueue(_ frame: SseFrame) -> SseEnqueueOutcome {
        let resumeTarget: CheckedContinuation<SseFrame?, Never>?
        let outcome: SseEnqueueOutcome

        lock.lock()
        if closed {
            resumeTarget = nil
            outcome = .closed
        } else if let pendingWaiter = waiter {
            waiter = nil
            resumeTarget = pendingWaiter
            outcome = .enqueued
        } else if frames.count < capacity {
            frames.append(frame)
            resumeTarget = nil
            outcome = .enqueued
        } else if frame.isTelemetry {
            // Drop oldest telemetry/keepalive frame (or oldest frame if all are telemetry) and keep freshest.
            if let oldestTelemetryIndex = frames.firstIndex(where: { $0.isTelemetry }) {
                frames.remove(at: oldestTelemetryIndex)
                frames.append(frame)
            } else if !frames.isEmpty {
                // Queue is full of unsent business events; drop this telemetry tick to avoid dropping events.
            }
            resumeTarget = nil
            outcome = .enqueued
        } else {
            // Business event queue overflow: mark closed and signal caller to disconnect slow client.
            closed = true
            frames.removeAll()
            resumeTarget = nil
            outcome = .overflowDisconnect
        }
        lock.unlock()

        if let resumeTarget {
            resumeTarget.resume(returning: frame)
        }
        return outcome
    }

    func dequeue() async -> SseFrame? {
        await withCheckedContinuation { continuation in
            let immediate: SseFrame??
            lock.lock()
            if !frames.isEmpty {
                immediate = .some(frames.removeFirst())
            } else if closed {
                immediate = .some(nil)
            } else {
                waiter = continuation
                immediate = nil
            }
            lock.unlock()

            if let value = immediate {
                continuation.resume(returning: value)
            }
        }
    }

    func close() {
        let pendingWaiter: CheckedContinuation<SseFrame?, Never>?
        lock.lock()
        closed = true
        frames.removeAll()
        pendingWaiter = waiter
        waiter = nil
        lock.unlock()
        pendingWaiter?.resume(returning: nil)
    }
}

// MARK: - Independent 8-Slot OpenMcpSseHub Actor

/// Dedicated SSE streaming pool completely decoupled from `HoyiNWHTTPServer`'s short-request worker pool.
/// - Enforces independent `maxConnections` (`8`) and per-connection `queueCapacity` (`64` frames).
/// - Telemetry & keepalive frames drop oldest on overflow; business events disconnect slow/stalled clients.
/// - Attaches passive `receive` EOF watcher to reclaim closed slots immediately.
/// - Emits periodic `: keepalive\n\n` every `25s` and supports `broadcastShutdownComment(...)` on suspend/reload.
public actor OpenMcpSseHub {
    private struct Slot {
        let id: String
        let clientId: String
        let sessionId: String?
        let transport: any OpenMcpSseTransport
        let buffer: SseConnectionBuffer
        var subscribeEvents: Bool
        var subscribeTelemetry: Bool
        var writerTask: Task<Void, Never>?
    }

    public let maxConnections: Int
    public let queueCapacity: Int
    public let keepaliveIntervalMs: Int64

    private let diagnostics: LanDiagnosticRecorder
    private var running = false
    private var slots: [String: Slot] = [:]
    private var keepaliveTask: Task<Void, Never>?

    public var activeCount: Int {
        slots.count
    }

    public var hasAvailableSlot: Bool {
        running && slots.count < maxConnections
    }

    public var telemetrySubscriberCount: Int {
        slots.values.reduce(0) { $0 + ($1.subscribeTelemetry ? 1 : 0) }
    }

    public var hasTelemetrySubscribers: Bool {
        slots.values.contains(where: \.subscribeTelemetry)
    }

    public init(
        maxConnections: Int = OpenMcpProtocol.maxSseConnections,
        queueCapacity: Int = OpenMcpProtocol.sseQueueCapacity,
        keepaliveIntervalMs: Int64 = OpenMcpProtocol.sseKeepaliveMs,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder()
    ) {
        self.maxConnections = max(1, maxConnections)
        self.queueCapacity = max(1, queueCapacity)
        self.keepaliveIntervalMs = max(20, keepaliveIntervalMs)
        self.diagnostics = diagnostics
    }

    public func start() {
        guard !running else { return }
        running = true
        let intervalMs = keepaliveIntervalMs
        keepaliveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(intervalMs))
                if Task.isCancelled { break }
                await self?.sendKeepaliveTick()
            }
        }
    }

    public func stop(shutdownComment: String? = nil) async {
        keepaliveTask?.cancel()
        keepaliveTask = nil
        if let shutdownComment, !shutdownComment.isEmpty {
            await broadcastShutdownComment(shutdownComment)
        } else {
            let allIds = Array(slots.keys)
            for id in allIds {
                closeConnection(id: id)
            }
        }
        running = false
    }

    /// Attaches an upgraded `NWConnection` directly to the SSE pool.
    /// Returns the assigned connection ID, or `nil` if the hub is stopped or all 8 slots are occupied.
    public func attach(
        clientId: String,
        sessionId: String?,
        connection: NWConnection,
        subscribeEvents: Bool = true,
        subscribeTelemetry: Bool = false,
        initialFrames: [String] = []
    ) -> String? {
        let transport = NWConnectionSseTransport(connection: connection)
        return attach(
            clientId: clientId,
            sessionId: sessionId,
            transport: transport,
            subscribeEvents: subscribeEvents,
            subscribeTelemetry: subscribeTelemetry,
            initialFrames: initialFrames
        )
    }

    /// Attaches an `OpenMcpSseTransport` to the SSE pool.
    public func attach(
        clientId: String,
        sessionId: String?,
        transport: any OpenMcpSseTransport,
        subscribeEvents: Bool = true,
        subscribeTelemetry: Bool = false,
        initialFrames: [String] = []
    ) -> String? {
        guard running, slots.count < maxConnections else {
            return nil
        }
        let id = String(UUID().uuidString.lowercased().prefix(8))
        let buffer = SseConnectionBuffer(capacity: queueCapacity)
        for frame in initialFrames {
            if buffer.enqueue(SseFrame(data: Data(frame.utf8), isTelemetry: false)) != .enqueued {
                buffer.close()
                transport.close()
                return nil
            }
        }

        var slot = Slot(
            id: id,
            clientId: clientId,
            sessionId: sessionId,
            transport: transport,
            buffer: buffer,
            subscribeEvents: subscribeEvents,
            subscribeTelemetry: subscribeTelemetry,
            writerTask: nil
        )

        slot.writerTask = Task { [weak self] in
            while let frame = await buffer.dequeue() {
                let ok = await transport.send(frame.data)
                if !ok {
                    break
                }
            }
            await self?.closeConnection(id: id)
        }

        slots[id] = slot

        transport.startEOFWatcher { [weak self] in
            Task { [weak self] in
                await self?.closeConnection(id: id)
            }
        }

        return id
    }

    public func updateSessionSubscriptions(
        sessionId: String,
        subscribeEvents: Bool,
        subscribeTelemetry: Bool
    ) {
        for id in slots.keys {
            if slots[id]?.sessionId == sessionId {
                slots[id]?.subscribeEvents = subscribeEvents
                slots[id]?.subscribeTelemetry = subscribeTelemetry
            }
        }
    }

    public func closeSession(sessionId: String) {
        let matching = slots.values.filter { $0.sessionId == sessionId }.map(\.id)
        for id in matching {
            closeConnection(id: id)
        }
    }

    public func closeClient(clientId: String) {
        let matching = slots.values.filter { $0.clientId == clientId }.map(\.id)
        for id in matching {
            closeConnection(id: id)
        }
    }

    public func broadcastBusinessEvent(_ event: OpenMcpEvent) {
        let frameData = Data(Self.formatBusinessEventFrame(event).utf8)
        let targetIds = slots.values.filter(\.subscribeEvents).map(\.id)
        for id in targetIds {
            guard let slot = slots[id] else { continue }
            let outcome = slot.buffer.enqueue(SseFrame(data: frameData, isTelemetry: false))
            if outcome != .enqueued {
                closeConnection(id: id)
            }
        }
    }

    public func broadcastTelemetry(payloadJSON: String) {
        guard hasTelemetrySubscribers else { return }
        let frameData = Data(Self.formatTelemetryFrame(payloadJSON: payloadJSON).utf8)
        let targetIds = slots.values.filter(\.subscribeTelemetry).map(\.id)
        for id in targetIds {
            guard let slot = slots[id] else { continue }
            let outcome = slot.buffer.enqueue(SseFrame(data: frameData, isTelemetry: true))
            if outcome == .closed {
                closeConnection(id: id)
            }
        }
    }

    /// Best-effort flushes a shutdown SSE comment (e.g. `: server-suspending-background\n\n` or
    /// `: server-reloading-backup\n\n`) to all connected SSE clients and closes every slot cleanly.
    public func broadcastShutdownComment(_ comment: String) async {
        let normalized: String
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(":") {
            normalized = "\(trimmed)\n\n"
        } else {
            normalized = ": \(trimmed)\n\n"
        }
        let commentData = Data(normalized.utf8)

        let activeSlots = Array(slots.values)
        slots.removeAll()

        for slot in activeSlots {
            slot.buffer.close()
            slot.writerTask?.cancel()
        }

        await withTaskGroup(of: Void.self) { group in
            for slot in activeSlots {
                group.addTask {
                    await slot.writerTask?.value
                    _ = await slot.transport.send(commentData)
                    slot.transport.close()
                }
            }
        }

        if !activeSlots.isEmpty {
            diagnostics.record(.sseClosed, service: .openMcp, reason: "shutdown_comment", count: activeSlots.count)
        }
    }

    public static func formatBusinessEventFrame(_ event: OpenMcpEvent) -> String {
        let rpc: OpenMcpJSONValue = .object([
            "jsonrpc": .string("2.0"),
            "method": .string("notifications/resources/updated"),
            "params": .object([
                "uri": .string(OpenMcpProtocol.resourceEvents),
                "event": event.toJSONValue(),
            ]),
        ])
        return "id: \(event.seq)\nevent: message\ndata: \(rpc.encodeString())\n\n"
    }

    public static func formatTelemetryFrame(payloadJSON: String) -> String {
        let parsedPayload = (try? OpenMcpJSONValue.parse(string: payloadJSON)) ?? .object(["status": .string("unavailable")])
        let rpc: OpenMcpJSONValue = .object([
            "jsonrpc": .string("2.0"),
            "method": .string("notifications/resources/updated"),
            "params": .object([
                "uri": .string(OpenMcpProtocol.resourceTelemetryLive),
                "data": parsedPayload,
            ]),
        ])
        return "event: message\ndata: \(rpc.encodeString())\n\n"
    }

    // MARK: - Internal

    private func sendKeepaliveTick() {
        guard running, !slots.isEmpty else { return }
        let data = Data(": keepalive\n\n".utf8)
        for id in Array(slots.keys) {
            guard let slot = slots[id] else { continue }
            let outcome = slot.buffer.enqueue(SseFrame(data: data, isTelemetry: true))
            if outcome == .closed {
                closeConnection(id: id)
            }
        }
    }

    private func closeConnection(id: String) {
        guard let removed = slots.removeValue(forKey: id) else { return }
        removed.buffer.close()
        removed.writerTask?.cancel()
        removed.transport.close()
        diagnostics.record(.sseClosed, service: .openMcp, count: slots.count)
    }
}
