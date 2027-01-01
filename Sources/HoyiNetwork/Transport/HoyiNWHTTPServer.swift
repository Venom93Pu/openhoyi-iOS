import Foundation
@preconcurrency import Network

public enum HoyiNWHTTPServerError: Error, Equatable, Sendable {
    case invalidPort(UInt16)
    case portInUse(UInt16)
    case localNetworkPermissionDenied
    case listenerFailed(String)
}

public struct HoyiNWHTTPServerConfig: Equatable, Sendable {
    public let serviceKind: LanServiceKind
    public let preferredPort: UInt16
    public let allowEphemeralFallback: Bool
    public let limits: HoyiHTTPLimits
    public let bonjour: BonjourServiceConfig?
    /// When `true`, binds strictly to `127.0.0.1` (ideal for hermetic loopback tests without LAN firewall prompts).
    public let loopbackOnly: Bool

    public init(
        serviceKind: LanServiceKind,
        preferredPort: UInt16,
        allowEphemeralFallback: Bool = true,
        limits: HoyiHTTPLimits = .openMcp,
        bonjour: BonjourServiceConfig? = nil,
        loopbackOnly: Bool = false
    ) {
        self.serviceKind = serviceKind
        self.preferredPort = preferredPort
        self.allowEphemeralFallback = allowEphemeralFallback
        self.limits = limits
        self.bonjour = bonjour
        self.loopbackOnly = loopbackOnly
    }
}

private final class AtomicOnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            if claimed { return false }
            claimed = true
            return true
        }
    }
}

/// Tracks asynchronous `NWListener` `.cancelled` completion so `stop()` waits until the
/// kernel listening socket is actually closed before returning (preventing rapid rebind `EADDRINUSE` races).
private final class ListenerCancellationWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var callbacks: [@Sendable () -> Void] = []

    func markCancelled() {
        let toInvoke: [@Sendable () -> Void] = lock.withLock {
            guard !cancelled else { return [] }
            cancelled = true
            let copy = callbacks
            callbacks.removeAll()
            return copy
        }
        for callback in toInvoke {
            callback()
        }
    }

    func waitUntilCancelled(queue: DispatchQueue, timeoutMs: Int = 500) async {
        let alreadyCancelled = lock.withLock { cancelled }
        if alreadyCancelled { return }

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = AtomicOnceGate()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            let complete: @Sendable () -> Void = {
                timer.cancel()
                if once.claim() {
                    continuation.resume()
                }
            }
            timer.schedule(deadline: .now() + .milliseconds(max(1, timeoutMs)))
            timer.setEventHandler {
                complete()
            }
            timer.resume()

            let immediate: Bool = lock.withLock {
                if cancelled {
                    return true
                }
                callbacks.append(complete)
                return false
            }
            if immediate {
                complete()
            }
        }
    }
}

/// Pure Apple `Network.framework` (`NWListener` + `NWConnection`) HTTP/1.1 server supporting:
/// - Strict bounded header/body parsing & `15s` short-request read timeout
/// - Bounded short-connection concurrency (`<=16`) & handler processing slots (`<=4`, `503` on overflow)
/// - Automatic ephemeral port `0` fallback on `EADDRINUSE`
/// - Local Network permission denial detection (`EACCES` / `kDNSServiceErr_PolicyDenied -65570`)
/// - Zero-slot-starvation `.sseUpgrade` ownership handoff to an independent SSE hub
public actor HoyiNWHTTPServer {
    public typealias RequestHandler = @Sendable (HTTPRequest) async -> HTTPAction
    public typealias StateObserver = @Sendable (LanServerState) async -> Void

    public let config: HoyiNWHTTPServerConfig
    public private(set) var state: LanServerState = .stopped

    private let diagnostics: LanDiagnosticRecorder
    private let onStateChanged: StateObserver?
    private let handler: RequestHandler

    private let listenerQueue: DispatchQueue
    private let ioQueue: DispatchQueue

    private var listener: NWListener?
    private var listenerCancellationWaiter: ListenerCancellationWaiter?
    private var activeShortConnections: [UUID: NWConnection] = [:]
    private var connectionTasks: [UUID: Task<Void, Never>] = [:]
    private var currentProcessingCount: Int = 0
    private var processingWaiters: [CheckedContinuation<Bool, Never>] = []
    private var generation: UInt64 = 0

    public var boundPort: UInt16? {
        state.runningPort
    }

    public var activeShortConnectionCount: Int {
        activeShortConnections.count
    }

    public var activeProcessingCount: Int {
        currentProcessingCount
    }

    public init(
        config: HoyiNWHTTPServerConfig,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder(),
        onStateChanged: StateObserver? = nil,
        handler: @escaping RequestHandler
    ) {
        self.config = config
        self.diagnostics = diagnostics
        self.onStateChanged = onStateChanged
        self.handler = handler
        let suffix = "\(config.serviceKind.rawValue).\(UUID().uuidString.prefix(8))"
        self.listenerQueue = DispatchQueue(label: "io.openhoyi.network.listener.\(suffix)")
        self.ioQueue = DispatchQueue(label: "io.openhoyi.network.io.\(suffix)", attributes: .concurrent)
    }

    @discardableResult
    public func start() async throws -> UInt16 {
        if case .running(let existingPort) = state {
            return existingPort
        }
        await stop(transitionTo: .starting)
        generation &+= 1
        let startGen = generation

        do {
            let port = try await startListener(on: config.preferredPort, generation: startGen)
            await transitionState(.running(port: port))
            diagnostics.record(.serverStarted, service: config.serviceKind, port: port)
            return port
        } catch HoyiNWHTTPServerError.portInUse(let busyPort) where config.allowEphemeralFallback && busyPort != 0 {
            diagnostics.record(.serverPortFallback, service: config.serviceKind, port: busyPort, code: "EADDRINUSE")
            let fallbackPort = try await startListener(on: 0, generation: startGen)
            await transitionState(.running(port: fallbackPort))
            diagnostics.record(.serverStarted, service: config.serviceKind, port: fallbackPort)
            return fallbackPort
        } catch HoyiNWHTTPServerError.localNetworkPermissionDenied {
            await transitionState(.localNetworkPermissionDenied)
            diagnostics.record(.serverPermissionDenied, service: config.serviceKind)
            throw HoyiNWHTTPServerError.localNetworkPermissionDenied
        } catch let error as HoyiNWHTTPServerError {
            await transitionState(.failed(String(describing: error)))
            diagnostics.record(.serverFailed, service: config.serviceKind, reason: "startup_error")
            throw error
        } catch {
            let mapped = HoyiNWHTTPServerError.listenerFailed(String(describing: error))
            await transitionState(.failed(String(describing: error)))
            diagnostics.record(.serverFailed, service: config.serviceKind, reason: "startup_exception")
            throw mapped
        }
    }

    public func stop(transitionTo targetState: LanServerState = .stopped) async {
        generation &+= 1
        let activeListener = listener
        let cancelWaiter = listenerCancellationWaiter
        listener = nil
        listenerCancellationWaiter = nil
        activeListener?.newConnectionHandler = nil
        activeListener?.cancel()

        let tasks = Array(connectionTasks.values)
        connectionTasks.removeAll()
        for task in tasks {
            task.cancel()
        }

        let connections = Array(activeShortConnections.values)
        activeShortConnections.removeAll()
        for conn in connections {
            conn.cancel()
        }

        let waiters = processingWaiters
        processingWaiters.removeAll()
        for waiter in waiters {
            waiter.resume(returning: false)
        }
        currentProcessingCount = 0

        if let cancelWaiter {
            await cancelWaiter.waitUntilCancelled(queue: listenerQueue, timeoutMs: 500)
        }
        activeListener?.stateUpdateHandler = nil

        let previousWasRunning = state.isRunning
        await transitionState(targetState)
        if previousWasRunning {
            if targetState == .suspendedInBackground {
                diagnostics.record(.serverBackgroundSuspended, service: config.serviceKind)
            } else {
                diagnostics.record(.serverStopped, service: config.serviceKind)
            }
        }
    }

    /// Updates Bonjour TXT advertisement (e.g. after user edits the local LAN display alias).
    public func updateBonjour(_ bonjour: BonjourServiceConfig?) {
        guard let listener else { return }
        if let bonjour {
            listener.service = BonjourServiceAdvertiser.makeListenerService(config: bonjour)
        } else {
            listener.service = nil
        }
    }

    /// Classifies a `NWError` from `NWListener` into a persistent `LanServerState` (usable in tests & runtime).
    public func applyListenerError(_ error: NWError) async {
        if BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(error) {
            await transitionState(.localNetworkPermissionDenied)
            diagnostics.record(.serverPermissionDenied, service: config.serviceKind)
        } else {
            await transitionState(.failed(String(describing: error)))
            diagnostics.record(.serverFailed, service: config.serviceKind, reason: "listener_error")
        }
    }

    // MARK: - Listener Setup

    private func startListener(on port: UInt16, generation expectedGen: UInt64) async throws -> UInt16 {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true

        let newListener: NWListener
        do {
            if config.loopbackOnly {
                let endpointPort: NWEndpoint.Port = (port == 0) ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
                parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
                newListener = try NWListener(using: parameters)
            } else if port == 0 {
                newListener = try NWListener(using: parameters)
            } else {
                guard let nwPort = NWEndpoint.Port(rawValue: port) else {
                    throw HoyiNWHTTPServerError.invalidPort(port)
                }
                newListener = try NWListener(using: parameters, on: nwPort)
            }
        } catch let err as NWError {
            if BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(err) {
                throw HoyiNWHTTPServerError.localNetworkPermissionDenied
            }
            if BonjourServiceAdvertiser.isAddressAlreadyInUse(err) {
                throw HoyiNWHTTPServerError.portInUse(port)
            }
            throw HoyiNWHTTPServerError.listenerFailed(String(describing: err))
        } catch {
            throw HoyiNWHTTPServerError.listenerFailed(String(describing: error))
        }

        if let bonjour = config.bonjour {
            newListener.service = BonjourServiceAdvertiser.makeListenerService(config: bonjour)
        }

        newListener.newConnectionHandler = { [weak self] connection in
            Task { [weak self] in
                await self?.acceptIncomingConnection(connection, generation: expectedGen)
            }
        }

        let cancelWaiter = ListenerCancellationWaiter()
        self.listener = newListener
        self.listenerCancellationWaiter = cancelWaiter

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = AtomicOnceGate()
            let startupTimer = DispatchSource.makeTimerSource(queue: listenerQueue)
            startupTimer.schedule(deadline: .now() + .seconds(5))
            startupTimer.setEventHandler {
                startupTimer.cancel()
                if once.claim() {
                    newListener.cancel()
                    continuation.resume(throwing: HoyiNWHTTPServerError.listenerFailed("listener startup timed out"))
                }
            }
            startupTimer.resume()

            newListener.stateUpdateHandler = { [weak self] listenerState in
                switch listenerState {
                case .ready:
                    startupTimer.cancel()
                    let actualPort = newListener.port?.rawValue ?? port
                    if once.claim() {
                        continuation.resume(returning: actualPort)
                    }
                case .waiting(let error):
                    if BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(error) {
                        startupTimer.cancel()
                        newListener.cancel()
                        if once.claim() {
                            continuation.resume(throwing: HoyiNWHTTPServerError.localNetworkPermissionDenied)
                        } else {
                            Task { [weak self] in
                                await self?.handlePostStartListenerFault(error, generation: expectedGen)
                            }
                        }
                    } else if BonjourServiceAdvertiser.isAddressAlreadyInUse(error) {
                        startupTimer.cancel()
                        newListener.cancel()
                        if once.claim() {
                            continuation.resume(throwing: HoyiNWHTTPServerError.portInUse(port))
                        } else {
                            Task { [weak self] in
                                await self?.handlePostStartListenerFault(error, generation: expectedGen)
                            }
                        }
                    }
                case .failed(let error):
                    startupTimer.cancel()
                    newListener.cancel()
                    if once.claim() {
                        if BonjourServiceAdvertiser.isLocalNetworkPermissionDenied(error) {
                            continuation.resume(throwing: HoyiNWHTTPServerError.localNetworkPermissionDenied)
                        } else if BonjourServiceAdvertiser.isAddressAlreadyInUse(error) {
                            continuation.resume(throwing: HoyiNWHTTPServerError.portInUse(port))
                        } else {
                            continuation.resume(throwing: HoyiNWHTTPServerError.listenerFailed(String(describing: error)))
                        }
                    } else {
                        Task { [weak self] in
                            await self?.handlePostStartListenerFault(error, generation: expectedGen)
                        }
                    }
                case .cancelled:
                    startupTimer.cancel()
                    cancelWaiter.markCancelled()
                    if once.claim() {
                        continuation.resume(throwing: HoyiNWHTTPServerError.listenerFailed("listener cancelled during startup"))
                    }
                default:
                    break
                }
            }
            newListener.start(queue: listenerQueue)
        }

        // Guard against a concurrent stop() while awaiting startup.
        guard self.generation == expectedGen else {
            newListener.cancel()
            throw HoyiNWHTTPServerError.listenerFailed("server stopped during startup")
        }
        return boundPort
    }

    private func handlePostStartListenerFault(_ error: NWError, generation expectedGen: UInt64) async {
        guard self.generation == expectedGen else { return }
        await applyListenerError(error)
    }

    private func transitionState(_ newState: LanServerState) async {
        guard state != newState else { return }
        state = newState
        if let onStateChanged {
            await onStateChanged(newState)
        }
    }

    // MARK: - Connection Lifecycle & Concurrency Caps

    private func acceptIncomingConnection(_ connection: NWConnection, generation expectedGen: UInt64) {
        guard self.generation == expectedGen, state.isRunning else {
            connection.cancel()
            return
        }

        if activeShortConnections.count >= config.limits.maxConcurrentShortConnections {
            diagnostics.record(
                .httpConcurrencyRejected,
                service: config.serviceKind,
                httpStatus: 503,
                count: activeShortConnections.count
            )
            let queue = ioQueue
            Task {
                await Self.rejectOverflowConnection(connection, queue: queue)
            }
            return
        }

        let connID = UUID()
        activeShortConnections[connID] = connection

        let limits = config.limits
        let queue = ioQueue
        let serviceKind = config.serviceKind
        let diagnostics = self.diagnostics
        let handler = self.handler

        let task = Task { [weak self] in
            await Self.serveShortConnection(
                connID: connID,
                connection: connection,
                queue: queue,
                limits: limits,
                serviceKind: serviceKind,
                diagnostics: diagnostics,
                handler: handler,
                server: self
            )
        }
        connectionTasks[connID] = task
    }

    private func releaseShortConnectionTracking(_ connID: UUID) {
        activeShortConnections.removeValue(forKey: connID)
        connectionTasks.removeValue(forKey: connID)
    }

    private func acquireProcessingSlot() async -> Bool {
        guard state.isRunning else { return false }
        if currentProcessingCount < config.limits.maxProcessingSlots {
            currentProcessingCount += 1
            return true
        }
        return await withCheckedContinuation { continuation in
            if !state.isRunning {
                continuation.resume(returning: false)
                return
            }
            processingWaiters.append(continuation)
        }
    }

    private func releaseProcessingSlot() {
        if !processingWaiters.isEmpty && state.isRunning {
            let next = processingWaiters.removeFirst()
            next.resume(returning: true)
        } else {
            currentProcessingCount = max(0, currentProcessingCount - 1)
        }
    }

    // MARK: - Connection I/O State Machine

    private static func rejectOverflowConnection(_ connection: NWConnection, queue: DispatchQueue) async {
        guard await waitUntilReady(connection: connection, queue: queue, timeoutMs: 1_000) else {
            connection.cancel()
            return
        }
        let payload = HTTPResponse.error(
            statusCode: 503,
            code: "SERVER_BUSY",
            message: "Too many concurrent connections"
        ).serializeHTTP11()
        _ = await sendAndFlush(connection: connection, data: payload, isFinal: true, queue: queue, timeoutMs: 1_500)
        connection.cancel()
    }

    private static func serveShortConnection(
        connID: UUID,
        connection: NWConnection,
        queue: DispatchQueue,
        limits: HoyiHTTPLimits,
        serviceKind: LanServiceKind,
        diagnostics: LanDiagnosticRecorder,
        handler: RequestHandler,
        server: HoyiNWHTTPServer?
    ) async {
        var handedOff = false
        var trackingReleased = false
        defer {
            if !handedOff {
                connection.cancel()
            }
            if !trackingReleased {
                Task { [weak server] in
                    await server?.releaseShortConnectionTracking(connID)
                }
            }
        }

        guard await waitUntilReady(connection: connection, queue: queue, timeoutMs: limits.readTimeoutMs) else {
            return
        }

        let remoteAddress = extractRemoteAddress(from: connection.endpoint)
        let readOutcome = await readRequest(
            connection: connection,
            remoteAddress: remoteAddress,
            limits: limits,
            queue: queue
        )

        let request: HTTPRequest
        switch readOutcome {
        case .request(let parsed):
            request = parsed
        case .emptyClose:
            return
        case .rejected(let failure):
            diagnostics.record(
                .httpParseRejected,
                service: serviceKind,
                httpStatus: failure.statusCode,
                code: failure.code
            )
            let data = HTTPResponse.error(statusCode: failure.statusCode, code: failure.code).serializeHTTP11()
            _ = await sendAndFlush(connection: connection, data: data, isFinal: true, queue: queue, timeoutMs: 2_000)
            return
        case .timedOut:
            diagnostics.record(.httpReadTimeout, service: serviceKind, httpStatus: 408)
            let data = HTTPResponse.error(statusCode: 408, code: "REQUEST_TIMEOUT").serializeHTTP11()
            _ = await sendAndFlush(connection: connection, data: data, isFinal: true, queue: queue, timeoutMs: 1_500)
            return
        }

        guard let server else { return }
        let acquired = await server.acquireProcessingSlot()
        guard acquired else {
            let data = HTTPResponse.error(statusCode: 503, code: "SERVER_UNAVAILABLE").serializeHTTP11()
            _ = await sendAndFlush(connection: connection, data: data, isFinal: true, queue: queue, timeoutMs: 1_500)
            return
        }

        var slotReleased = false
        let action = await handler(request)

        switch action {
        case .response(let response):
            await server.releaseProcessingSlot()
            slotReleased = true
            let payload = response.serializeHTTP11()
            _ = await sendAndFlush(connection: connection, data: payload, isFinal: true, queue: queue, timeoutMs: 5_000)
            connection.cancel()
            await server.releaseShortConnectionTracking(connID)
            trackingReleased = true

        case .sseUpgrade(let statusCode, let headers, let onUpgraded):
            let headerBytes = HTTPResponse.serializeSSEHeaders(statusCode: statusCode, headers: headers)
            let wroteHeaders = await sendAndFlush(
                connection: connection,
                data: headerBytes,
                isFinal: false,
                queue: queue,
                timeoutMs: 3_000
            )
            // Release short-request & processing slots immediately before transferring SSE ownership.
            await server.releaseShortConnectionTracking(connID)
            trackingReleased = true
            await server.releaseProcessingSlot()
            slotReleased = true

            guard wroteHeaders else {
                connection.cancel()
                return
            }
            let accepted = await onUpgraded(connection)
            if accepted {
                handedOff = true
                diagnostics.record(.sseUpgraded, service: serviceKind, httpStatus: statusCode)
            } else {
                diagnostics.record(.ssePoolRejected, service: serviceKind, httpStatus: 503)
                connection.cancel()
            }
        }

        if !slotReleased {
            await server.releaseProcessingSlot()
        }
    }

    private enum ReadRequestOutcome: Sendable {
        case request(HTTPRequest)
        case emptyClose
        case rejected(HTTPParseFailure)
        case timedOut
    }

    private static func readRequest(
        connection: NWConnection,
        remoteAddress: String,
        limits: HoyiHTTPLimits,
        queue: DispatchQueue
    ) async -> ReadRequestOutcome {
        var parser = HoyiHTTPIncrementalParser(limits: limits, remoteAddress: remoteAddress)
        let deadline = ContinuousClock.now + .milliseconds(limits.readTimeoutMs)

        while true {
            let remaining = deadline - ContinuousClock.now
            let remainingMs = Int64(remaining.components.seconds * 1_000)
                + Int64(remaining.components.attoseconds / 1_000_000_000_000_000)
            if remainingMs <= 0 {
                return .timedOut
            }

            let chunkOutcome = await receiveChunk(
                connection: connection,
                maxBytes: 16_384,
                timeoutMs: remainingMs,
                queue: queue
            )
            switch chunkOutcome {
            case .data(let data):
                switch parser.feed(data) {
                case .needMoreData:
                    continue
                case .complete(let request):
                    return .request(request)
                case .rejected(let failure):
                    return .rejected(failure)
                }
            case .eof:
                if !parser.hasReceivedAnyBytes {
                    return .emptyClose
                }
                return .rejected(HTTPParseFailure(statusCode: 400, code: "TRUNCATED_REQUEST", detail: "Unexpected EOF"))
            case .timedOut:
                return .timedOut
            case .error:
                return .emptyClose
            }
        }
    }

    private enum ReceiveChunkOutcome: Sendable {
        case data(Data)
        case eof
        case timedOut
        case error
    }

    private static func receiveChunk(
        connection: NWConnection,
        maxBytes: Int,
        timeoutMs: Int64,
        queue: DispatchQueue
    ) async -> ReceiveChunkOutcome {
        await withCheckedContinuation { continuation in
            let once = AtomicOnceGate()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(max(1, timeoutMs))))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    continuation.resume(returning: .timedOut)
                }
            }
            timer.resume()

            connection.receive(minimumIncompleteLength: 1, maximumLength: maxBytes) { content, _, isComplete, error in
                timer.cancel()
                guard once.claim() else { return }
                if let content, !content.isEmpty {
                    continuation.resume(returning: .data(content))
                } else if isComplete {
                    continuation.resume(returning: .eof)
                } else if error != nil {
                    continuation.resume(returning: .error)
                } else {
                    continuation.resume(returning: .eof)
                }
            }
        }
    }

    private static func waitUntilReady(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutMs: Int64
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = AtomicOnceGate()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(max(1, timeoutMs))))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    connection.cancel()
                    continuation.resume(returning: false)
                }
            }
            timer.resume()

            connection.stateUpdateHandler = { connState in
                switch connState {
                case .ready:
                    timer.cancel()
                    connection.stateUpdateHandler = nil
                    if once.claim() {
                        continuation.resume(returning: true)
                    }
                case .failed, .cancelled:
                    timer.cancel()
                    connection.stateUpdateHandler = nil
                    if once.claim() {
                        continuation.resume(returning: false)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func sendAndFlush(
        connection: NWConnection,
        data: Data,
        isFinal: Bool,
        queue: DispatchQueue,
        timeoutMs: Int64
    ) async -> Bool {
        await withCheckedContinuation { continuation in
            let once = AtomicOnceGate()
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + .milliseconds(Int(max(1, timeoutMs))))
            timer.setEventHandler {
                timer.cancel()
                if once.claim() {
                    continuation.resume(returning: false)
                }
            }
            timer.resume()

            let context: NWConnection.ContentContext = isFinal ? .finalMessage : .defaultMessage
            connection.send(
                content: data,
                contentContext: context,
                isComplete: isFinal,
                completion: .contentProcessed { error in
                    timer.cancel()
                    if once.claim() {
                        continuation.resume(returning: error == nil)
                    }
                }
            )
        }
    }

    /// Normalizes `NWEndpoint` peer addresses (strips IPv6 zone IDs and unwraps `::ffff:a.b.c.d`).
    public static func extractRemoteAddress(from endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else {
            return ""
        }
        let raw: String
        switch host {
        case .ipv4(let v4):
            raw = v4.debugDescription
        case .ipv6(let v6):
            raw = v6.debugDescription
        case .name(let hostname, _):
            raw = hostname
        @unknown default:
            return ""
        }
        let withoutZone = raw.split(separator: "%", maxSplits: 1).first.map(String.init) ?? raw
        let lower = withoutZone.lowercased()
        if lower.hasPrefix("::ffff:") {
            return String(withoutZone.dropFirst("::ffff:".count))
        }
        return withoutZone
    }
}
