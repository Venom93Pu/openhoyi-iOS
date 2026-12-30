import Foundation
import HoyiData

/// OpenHOYI Open MCP Server Host (`Streamable HTTP + SSE`, MCP `2025-03-26`):
/// - `OPTIONS *` CORS preflight
/// - `/v1/mcp-pair/{hello,request,poll}` with 6-digit PIN (`60s` TTL), dual `clientId`+`IP` 5-failure 5m lockout,
///   one-shot `bearerToken` delivery erased on first poll, and immediate PIN rotation on approval
/// - `POST/GET/DELETE /v1/mcp` with constant-time Bearer SHA-256 auth, JSON-RPC 2.0, `202` notifications,
///   dynamic Scope filtering + `-32003 Forbidden`, `MAX_SESSIONS = 16` LRU + `30m` TTL, `Last-Event-ID` catch-up,
///   `resources/subscribe` live telemetry, and HTTP `503` when writes are paused during backup/suspend barriers.
public actor OpenMcpServerHost {
    public struct ActivePinInfo: Equatable, Sendable {
        public let pin: String
        public let expiresAtMs: Int64

        public init(pin: String, expiresAtMs: Int64) {
            self.pin = pin
            self.expiresAtMs = expiresAtMs
        }
    }

    public struct PendingPairRequest: Equatable, Sendable {
        public let pairSessionId: String
        public let clientId: String
        public let clientDeviceName: String
        public let clientAppId: String
        public let requestedScopes: Set<OpenMcpScope>
        public let confirmationPin: String
        public let createdAtMs: Int64
        public let expiresAtMs: Int64
        public var status: String
        public var grantedScopes: Set<OpenMcpScope>
        var pendingTokenDelivery: String?
        var tokenDelivered: Bool

        public init(
            pairSessionId: String,
            clientId: String,
            clientDeviceName: String,
            clientAppId: String,
            requestedScopes: Set<OpenMcpScope>,
            confirmationPin: String,
            createdAtMs: Int64,
            expiresAtMs: Int64,
            status: String = OpenMcpProtocol.pairStatusPending,
            grantedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
        ) {
            self.pairSessionId = pairSessionId
            self.clientId = clientId
            self.clientDeviceName = clientDeviceName
            self.clientAppId = clientAppId
            self.requestedScopes = requestedScopes
            self.confirmationPin = confirmationPin
            self.createdAtMs = createdAtMs
            self.expiresAtMs = expiresAtMs
            self.status = status
            self.grantedScopes = grantedScopes
            self.pendingTokenDelivery = nil
            self.tokenDelivered = false
        }
    }

    public struct McpSession: Equatable, Sendable {
        public let sessionId: String
        public let clientId: String
        public let clientName: String
        public let createdAtMs: Int64
        public var lastActiveAtMs: Int64
        public var subscribeEvents: Bool
        public var subscribeTelemetry: Bool
    }

    private struct FailureState: Sendable {
        var count: Int = 0
        var lockedUntilMs: Int64 = 0
    }

    public typealias PendingPairsObserver = @Sendable ([PendingPairRequest]) async -> Void
    public typealias ClientPairedObserver = @Sendable (String, String, Set<OpenMcpScope>) async -> Void

    private var identity: LanWireIdentity
    private let serverVersionName: String
    public let clientStore: OpenMcpClientStore
    public let eventLog: OpenEventLog
    public let sseHub: OpenMcpSseHub
    public let toolRegistry: OpenMcpToolRegistry
    private let diagnostics: LanDiagnosticRecorder
    private let clock: @Sendable () -> Int64
    private var onPendingPairRequestsChanged: PendingPairsObserver?
    private var onClientPaired: ClientPairedObserver?

    private var sessions: [String: McpSession] = [:]
    private var pairOrder: [String] = []
    private var pairSessions: [String: PendingPairRequest] = [:]
    private var failureStates: [String: FailureState] = [:]
    private var activePin: String?
    private var activePinExpiresAtMs: Int64 = 0

    public init(
        identity: LanWireIdentity,
        serverVersionName: String = "1.0.0",
        clientStore: OpenMcpClientStore,
        eventLog: OpenEventLog,
        sseHub: OpenMcpSseHub,
        toolRegistry: OpenMcpToolRegistry,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder(),
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        onPendingPairRequestsChanged: PendingPairsObserver? = nil,
        onClientPaired: ClientPairedObserver? = nil
    ) {
        self.identity = identity
        self.serverVersionName = serverVersionName
        self.clientStore = clientStore
        self.eventLog = eventLog
        self.sseHub = sseHub
        self.toolRegistry = toolRegistry
        self.diagnostics = diagnostics
        self.clock = clock
        self.onPendingPairRequestsChanged = onPendingPairRequestsChanged
        self.onClientPaired = onClientPaired
    }

    // MARK: - Lifecycle & Configuration Hooks

    public nonisolated func makeRequestHandler() -> HoyiNWHTTPServer.RequestHandler {
        { [weak self] request in
            guard let self else {
                return .response(.error(statusCode: 503, code: "SERVER_UNAVAILABLE"))
            }
            return await self.handleRequest(request)
        }
    }

    public func setObservers(
        onPendingPairRequestsChanged: PendingPairsObserver? = nil,
        onClientPaired: ClientPairedObserver? = nil
    ) {
        self.onPendingPairRequestsChanged = onPendingPairRequestsChanged
        self.onClientPaired = onClientPaired
    }

    public func updateIdentity(_ newIdentity: LanWireIdentity) {
        self.identity = newIdentity
    }

    public func activeSessionCount() -> Int {
        pruneIdleSessions(now: clock())
        return sessions.count
    }

    public func setAcceptingWrites(_ accepting: Bool) async {
        await toolRegistry.setAcceptingWrites(accepting)
    }

    public func inFlightWriteCount() async -> Int {
        await toolRegistry.inFlightWriteCount
    }

    public func waitForInFlightWritesToDrain(timeoutMs: Int64 = 15_000) async -> Bool {
        await toolRegistry.waitForInFlightWritesToDrain(timeoutMs: timeoutMs)
    }

    /// Wipes all in-memory transient pairing PINs, pending requests, lockouts, and MCP sessions
    /// (called on sandbox switches and teardown).
    public func clearTransientState() async {
        let allSessionIds = Array(sessions.keys)
        sessions.removeAll()
        for sid in allSessionIds {
            await sseHub.closeSession(sessionId: sid)
        }
        pairOrder.removeAll()
        pairSessions.removeAll()
        failureStates.removeAll()
        activePin = nil
        activePinExpiresAtMs = 0
        await onPendingPairRequestsChanged?([])
    }

    // MARK: - Business Events & Telemetry Broadcast

    @discardableResult
    public func emitBusinessEvent(
        type: String,
        shotId: String? = nil,
        proposalId: String? = nil,
        summary: OpenMcpJSONValue = .object([:]),
        occurredAtMs: Int64? = nil
    ) async -> OpenMcpEvent {
        let ev = await eventLog.append(
            type: type,
            shotId: shotId,
            proposalId: proposalId,
            summary: summary,
            occurredAtMs: occurredAtMs ?? clock()
        )
        await sseHub.broadcastBusinessEvent(ev)
        return ev
    }

    public func broadcastLiveTelemetry(payloadJSON: String) async {
        if await sseHub.hasTelemetrySubscribers {
            await sseHub.broadcastTelemetry(payloadJSON: payloadJSON)
        }
    }

    // MARK: - Client & Pairing Management

    public func revokeClientConnections(clientId: String) async {
        let toRemove = sessions.values.filter { $0.clientId == clientId }.map(\.sessionId)
        for sid in toRemove {
            sessions.removeValue(forKey: sid)
        }
        await sseHub.closeClient(clientId: clientId)
    }

    @discardableResult
    public func revokeClient(clientId: String) async throws -> Bool {
        let removed = try await clientStore.revokeClient(clientId: clientId)
        if removed {
            await revokeClientConnections(clientId: clientId)
        }
        return removed
    }

    public func ensureActivePin() -> ActivePinInfo {
        let now = clock()
        if let existing = activePin, now < activePinExpiresAtMs {
            return ActivePinInfo(pin: existing, expiresAtMs: activePinExpiresAtMs)
        }
        return rotatePin()
    }

    public func rotatePin() -> ActivePinInfo {
        let now = clock()
        let next = OpenMcpProtocol.generatePin6()
        activePin = next
        activePinExpiresAtMs = now + OpenMcpProtocol.pairPinTTLMs
        return ActivePinInfo(pin: next, expiresAtMs: activePinExpiresAtMs)
    }

    public func currentPinInfo() -> ActivePinInfo? {
        let now = clock()
        guard let pin = activePin, now < activePinExpiresAtMs else { return nil }
        return ActivePinInfo(pin: pin, expiresAtMs: activePinExpiresAtMs)
    }

    public func getPendingPairRequests() -> [PendingPairRequest] {
        pruneExpiredPairings(now: clock())
        return pairOrder.compactMap { pairSessions[$0] }
            .filter { $0.status == OpenMcpProtocol.pairStatusPending }
    }

    /// Approves a pending pairing request. Defaults strictly to `[.read]` ONLY unless caller passes
    /// user-confirmed scopes; generates a fresh `ohmcp_<48hex>` token for one-shot poll delivery
    /// and immediately invalidates the active PIN so it cannot be reused.
    @discardableResult
    public func approvePairRequest(
        pairSessionId: String,
        grantedScopes: Set<OpenMcpScope> = OpenMcpScope.defaultScopes
    ) async throws -> Bool {
        let now = clock()
        pruneExpiredPairings(now: now)
        guard var req = pairSessions[pairSessionId],
              req.status == OpenMcpProtocol.pairStatusPending else {
            return false
        }
        let effectiveScopes = grantedScopes.isEmpty ? OpenMcpScope.defaultScopes : grantedScopes.union([.read])
        let rawToken = OpenMcpProtocol.generateBearerToken()

        req.status = OpenMcpProtocol.pairStatusApproved
        req.grantedScopes = effectiveScopes
        req.pendingTokenDelivery = rawToken
        req.tokenDelivered = false
        pairSessions[pairSessionId] = req

        // Invalidate/rotate PIN immediately after approval so old PIN cannot be reused.
        activePin = nil
        activePinExpiresAtMs = 0

        let cleanName = req.clientDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? req.clientId
            : req.clientDeviceName
        _ = try await clientStore.registerClient(
            clientId: req.clientId,
            clientName: cleanName,
            clientAppId: req.clientAppId,
            origin: .paired,
            rawToken: rawToken,
            scopes: effectiveScopes,
            createdAtMs: now
        )
        let pending = getPendingPairRequests()
        await onClientPaired?(req.clientId, cleanName, effectiveScopes)
        await onPendingPairRequestsChanged?(pending)
        return true
    }

    @discardableResult
    public func rejectPairRequest(pairSessionId: String) async -> Bool {
        guard var req = pairSessions[pairSessionId],
              req.status == OpenMcpProtocol.pairStatusPending else {
            return false
        }
        req.status = OpenMcpProtocol.pairStatusRejected
        req.pendingTokenDelivery = nil
        pairSessions[pairSessionId] = req
        await onPendingPairRequestsChanged?(getPendingPairRequests())
        return true
    }

    // MARK: - HTTP Router

    public func handleRequest(_ request: HTTPRequest) async -> HTTPAction {
        if request.method == "OPTIONS" {
            return .response(.empty(statusCode: 204, extraHeaders: Self.corsHeaders))
        }
        switch request.path {
        case OpenMcpProtocol.pairHelloPath:
            return .response(await handlePairHello(request))
        case OpenMcpProtocol.pairRequestPath:
            return .response(await handlePairRequest(request))
        case OpenMcpProtocol.pairPollPath:
            return .response(handlePairPoll(request))
        case OpenMcpProtocol.mcpPath:
            return await handleMcp(request)
        default:
            return .response(.json(statusCode: 404, string: #"{"error":"NOT_FOUND"}"#, extraHeaders: Self.corsHeaders))
        }
    }

    // MARK: - Pairing Endpoints

    private func handlePairHello(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "GET" else {
            return .json(statusCode: 405, string: #"{"error":"METHOD_NOT_ALLOWED"}"#, extraHeaders: Self.corsHeaders)
        }
        let sid = await clientStore.serverId()
        let body: OpenMcpJSONValue = .object([
            "protocolVersion": .int(Int64(OpenMcpProtocol.pairProtocolVersion)),
            "mcpProtocolVersion": .string(OpenMcpProtocol.defaultProtocolVersion),
            "serverId": .string(sid),
            "serverAppId": .string(identity.serverAppId),
            "serverBuildType": .string(identity.serverBuildType),
            "serverVersionName": .string(serverVersionName),
            "deviceName": .string(identity.displayName),
            "mcpPath": .string(OpenMcpProtocol.mcpPath),
            "availableScopes": .array(OpenMcpScope.allCases.map { .string($0.wire) }),
        ])
        return .json(statusCode: 200, string: body.encodeString(), extraHeaders: Self.corsHeaders)
    }

    private func handlePairRequest(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "POST" else {
            return .json(statusCode: 405, string: #"{"error":"METHOD_NOT_ALLOWED"}"#, extraHeaders: Self.corsHeaders)
        }
        guard let root = (try? OpenMcpJSONValue.parse(data: request.body))?.objectValue else {
            return .json(statusCode: 400, string: #"{"error":"BAD_JSON"}"#, extraHeaders: Self.corsHeaders)
        }
        let pin = root["pin"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawClientId = root["clientId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let clientId = rawClientId.isEmpty ? "mcp-\(UUID().uuidString.prefix(8).lowercased())" : String(rawClientId.prefix(80))
        let rawDeviceName = root["clientDeviceName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? root["clientName"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? ""
        let deviceName = String((rawDeviceName.isEmpty ? clientId : rawDeviceName).prefix(64))
        let appId = String((root["clientAppId"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").prefix(80))
        let rawScopes = root["requestedScopes"]?.arrayValue?.compactMap(\.stringValue)
        let requestedScopes = OpenMcpScope.parseList(rawScopes)

        let now = clock()
        pruneExpiredPairings(now: now)

        // Dual-dimension rate limit keys: BOTH clientId AND ip:<remoteAddress>.
        var rateKeys: [String] = ["client:\(clientId)"]
        let ip = request.remoteAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ip.isEmpty {
            rateKeys.append("ip:\(ip)")
        }

        // Check lockout across all rate keys.
        var maxLockedUntil: Int64 = 0
        for key in rateKeys {
            if let st = failureStates[key], now < st.lockedUntilMs {
                maxLockedUntil = max(maxLockedUntil, st.lockedUntilMs)
            }
        }
        if maxLockedUntil > now {
            let retryAfterSec = max(1, (maxLockedUntil - now + 999) / 1_000)
            diagnostics.record(.syncPairLocked, service: .openMcp, httpStatus: 429, code: "RATE_LIMITED")
            let body: OpenMcpJSONValue = .object([
                "error": .string("RATE_LIMITED"),
                "retryAfterSeconds": .int(retryAfterSec),
            ])
            return .json(statusCode: 429, string: body.encodeString(), extraHeaders: Self.corsHeaders)
        }

        let pinValid: Bool
        if let currentPin = activePin, now < activePinExpiresAtMs {
            pinValid = OpenMcpProtocol.constantTimeEquals(currentPin, pin)
        } else {
            pinValid = false
        }

        guard pinValid else {
            for key in rateKeys {
                var st = failureStates[key] ?? FailureState()
                st.count += 1
                if st.count >= OpenMcpProtocol.pairMaxFailures {
                    st.count = 0
                    st.lockedUntilMs = now + OpenMcpProtocol.pairLockoutMs
                }
                failureStates[key] = st
            }
            diagnostics.record(.mcpAuthFailed, service: .openMcp, httpStatus: 401, code: "INVALID_OR_EXPIRED_PIN")
            return .json(
                statusCode: 401,
                string: OpenMcpJSONValue.object(["error": .string("INVALID_OR_EXPIRED_PIN")]).encodeString(),
                extraHeaders: Self.corsHeaders
            )
        }

        for key in rateKeys {
            failureStates.removeValue(forKey: key)
        }

        let pairSessionId = UUID().uuidString.lowercased()
        let created = PendingPairRequest(
            pairSessionId: pairSessionId,
            clientId: clientId,
            clientDeviceName: deviceName,
            clientAppId: appId,
            requestedScopes: requestedScopes,
            confirmationPin: pin,
            createdAtMs: now,
            expiresAtMs: now + OpenMcpProtocol.pairPinTTLMs
        )
        pairOrder.append(pairSessionId)
        pairSessions[pairSessionId] = created

        await onPendingPairRequestsChanged?(getPendingPairRequests())

        let resp: OpenMcpJSONValue = .object([
            "pairSessionId": .string(created.pairSessionId),
            "status": .string(created.status),
            "expiresAtMs": .int(created.expiresAtMs),
        ])
        return .json(statusCode: 200, string: resp.encodeString(), extraHeaders: Self.corsHeaders)
    }

    private func handlePairPoll(_ request: HTTPRequest) -> HTTPResponse {
        guard request.method == "GET" else {
            return .json(statusCode: 405, string: #"{"error":"METHOD_NOT_ALLOWED"}"#, extraHeaders: Self.corsHeaders)
        }
        guard let pairSessionId = request.queryValue("pairSessionId")?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pairSessionId.isEmpty else {
            return .json(statusCode: 400, string: #"{"error":"MISSING_PAIR_SESSION_ID"}"#, extraHeaders: Self.corsHeaders)
        }
        let now = clock()
        pruneExpiredPairings(now: now)
        guard var req = pairSessions[pairSessionId] else {
            return .json(statusCode: 404, string: #"{"error":"NOT_FOUND"}"#, extraHeaders: Self.corsHeaders)
        }

        var respObj: [String: OpenMcpJSONValue] = [
            "pairSessionId": .string(req.pairSessionId),
            "status": .string(req.status),
        ]
        if req.status == OpenMcpProtocol.pairStatusApproved {
            respObj["clientId"] = .string(req.clientId)
            respObj["mcpPath"] = .string(OpenMcpProtocol.mcpPath)
            respObj["grantedScopes"] = .array(OpenMcpScope.sortedWires(req.grantedScopes).map(OpenMcpJSONValue.string))
            if !req.tokenDelivered, let token = req.pendingTokenDelivery {
                respObj["bearerToken"] = .string(token)
                req.tokenDelivered = true
                req.pendingTokenDelivery = nil
                pairSessions[pairSessionId] = req
            }
        }
        return .json(statusCode: 200, string: OpenMcpJSONValue.object(respObj).encodeString(), extraHeaders: Self.corsHeaders)
    }

    private func pruneExpiredPairings(now: Int64) {
        var keepOrder: [String] = []
        for id in pairOrder {
            guard var req = pairSessions[id] else { continue }
            if req.status == OpenMcpProtocol.pairStatusPending && now >= req.expiresAtMs {
                req.status = OpenMcpProtocol.pairStatusExpired
                req.pendingTokenDelivery = nil
                pairSessions[id] = req
            }
            if now - req.createdAtMs > 10 * 60 * 1_000 {
                pairSessions.removeValue(forKey: id)
            } else {
                keepOrder.append(id)
            }
        }
        pairOrder = keepOrder
    }

    // MARK: - MCP Streamable HTTP Endpoints

    private func authenticate(_ request: HTTPRequest) async -> OpenMcpClientStore.ClientRecord? {
        guard let auth = request.header(OpenMcpProtocol.headerAuthorization)?.trimmingCharacters(in: .whitespacesAndNewlines),
              auth.lowercased().hasPrefix("bearer ") else {
            return nil
        }
        let token = String(auth.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty,
              let client = await clientStore.authenticate(rawToken: token) else {
            return nil
        }
        await clientStore.recordActivity(clientId: client.clientId, atMs: clock())
        return client
    }

    private func handleMcp(_ request: HTTPRequest) async -> HTTPAction {
        guard let client = await authenticate(request) else {
            diagnostics.record(.mcpAuthFailed, service: .openMcp, httpStatus: 401, code: "UNAUTHORIZED")
            var headers = Self.corsHeaders
            headers["WWW-Authenticate"] = "Bearer"
            let body = OpenMcpJSONValue.object([
                "error": .string("UNAUTHORIZED"),
                "message": .string("Valid Authorization: Bearer <token> required"),
            ]).encodeString()
            return .response(.json(statusCode: 401, string: body, extraHeaders: headers))
        }

        pruneIdleSessions(now: clock())

        switch request.method {
        case "POST":
            return .response(await handleMcpPost(request, client: client))
        case "GET":
            return await handleMcpGetSse(request, client: client)
        case "DELETE":
            return .response(await handleMcpDelete(request, client: client))
        default:
            return .response(.json(statusCode: 405, string: #"{"error":"METHOD_NOT_ALLOWED"}"#, extraHeaders: Self.corsHeaders))
        }
    }

    private func handleMcpDelete(
        _ request: HTTPRequest,
        client: OpenMcpClientStore.ClientRecord
    ) async -> HTTPResponse {
        if let sid = request.header(OpenMcpProtocol.headerSessionId)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sid.isEmpty,
           let existing = sessions[sid],
           existing.clientId == client.clientId {
            sessions.removeValue(forKey: sid)
            await sseHub.closeSession(sessionId: sid)
        }
        return .empty(statusCode: 204, extraHeaders: Self.corsHeaders)
    }

    private func handleMcpGetSse(
        _ request: HTTPRequest,
        client: OpenMcpClientStore.ClientRecord
    ) async -> HTTPAction {
        let accept = request.header("accept")?.lowercased() ?? ""
        if !accept.isEmpty && !accept.contains("text/event-stream") && !accept.contains("*/*") {
            return .response(.json(statusCode: 406, string: #"{"error":"NOT_ACCEPTABLE"}"#, extraHeaders: Self.corsHeaders))
        }

        guard await sseHub.hasAvailableSlot else {
            diagnostics.record(.ssePoolRejected, service: .openMcp, httpStatus: 503)
            return .response(.json(statusCode: 503, string: #"{"error":"SSE_POOL_FULL"}"#, extraHeaders: Self.corsHeaders))
        }

        let reqSid = request.header(OpenMcpProtocol.headerSessionId)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var session: McpSession?
        if let reqSid, !reqSid.isEmpty, var existing = sessions[reqSid], existing.clientId == client.clientId {
            existing.lastActiveAtMs = clock()
            sessions[reqSid] = existing
            session = existing
        }

        let telParam = request.queryValue("telemetry")?.lowercased()
        let subscribeTelemetry = (session?.subscribeTelemetry == true) || telParam == "1" || telParam == "true"
        let subscribeEvents = session?.subscribeEvents ?? true

        let lastEventId = request.header(OpenMcpProtocol.headerLastEventId)
            .flatMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let replayFrames: [String]
        if let lastEventId {
            let missed = await eventLog.since(afterSeq: lastEventId, limit: OpenMcpProtocol.maxEventLogSize)
            replayFrames = missed.map(OpenMcpSseHub.formatBusinessEventFrame)
        } else {
            replayFrames = []
        }

        let serverId = await clientStore.serverId()
        let latestSeq = await eventLog.latestSeq()
        let initialFrames = [": connected server=\(serverId) latestSeq=\(latestSeq)\n\n"] + replayFrames

        var extraHeaders = Self.corsHeaders
        if let session {
            extraHeaders[OpenMcpProtocol.headerSessionId] = session.sessionId
        }

        let hub = self.sseHub
        let clientId = client.clientId
        let sessionId = session?.sessionId
        return .sseUpgrade(statusCode: 200, headers: extraHeaders) { connection in
            let attached = await hub.attach(
                clientId: clientId,
                sessionId: sessionId,
                connection: connection,
                subscribeEvents: subscribeEvents,
                subscribeTelemetry: subscribeTelemetry,
                initialFrames: initialFrames
            )
            return attached != nil
        }
    }

    private func handleMcpPost(
        _ request: HTTPRequest,
        client: OpenMcpClientStore.ClientRecord
    ) async -> HTTPResponse {
        guard let root = (try? OpenMcpJSONValue.parse(data: request.body))?.objectValue else {
            return .json(
                statusCode: 400,
                string: Self.rpcError(id: .null, code: -32700, message: "Parse error: invalid JSON").encodeString(),
                extraHeaders: Self.corsHeaders
            )
        }

        let idValue = root["id"] ?? .null
        let hasId = root["id"] != nil && !idValue.isNull
        let method = root["method"]?.stringValue ?? ""
        let params = root["params"]?.objectValue ?? [:]

        let incomingSid = request.header(OpenMcpProtocol.headerSessionId)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var activeSession: McpSession?
        if let incomingSid, !incomingSid.isEmpty, var existing = sessions[incomingSid], existing.clientId == client.clientId {
            existing.lastActiveAtMs = clock()
            sessions[incomingSid] = existing
            activeSession = existing
        }

        guard !method.isEmpty else {
            return .json(
                statusCode: 400,
                string: Self.rpcError(id: idValue, code: -32600, message: "Invalid Request: missing method").encodeString(),
                extraHeaders: Self.corsHeaders
            )
        }

        // JSON-RPC notifications (no id) return 202 Accepted per MCP Streamable HTTP spec.
        if !hasId {
            return .empty(statusCode: 202, extraHeaders: Self.corsHeaders)
        }

        var responseHeaders = Self.corsHeaders
        if let activeSession {
            responseHeaders[OpenMcpProtocol.headerSessionId] = activeSession.sessionId
        }

        let rpcResponse: OpenMcpJSONValue
        switch method {
        case "initialize":
            let session = await createSession(for: client)
            responseHeaders[OpenMcpProtocol.headerSessionId] = session.sessionId
            let negotiated = OpenMcpProtocol.negotiateProtocolVersion(params["protocolVersion"]?.stringValue)
            let result: OpenMcpJSONValue = .object([
                "protocolVersion": .string(negotiated),
                "capabilities": .object([
                    "tools": .object(["listChanged": .bool(true)]),
                    "resources": .object(["subscribe": .bool(true), "listChanged": .bool(false)]),
                ]),
                "serverInfo": .object([
                    "name": .string("openhoyi"),
                    "title": .string("OpenHOYI (\(identity.displayName))"),
                    "version": .string(serverVersionName),
                ]),
                "instructions": .string(OpenMcpProtocol.serverInstructions),
            ])
            rpcResponse = Self.rpcResult(id: idValue, result: result)

        case "ping":
            rpcResponse = Self.rpcResult(id: idValue, result: .object([:]))

        case "tools/list":
            let visible = await toolRegistry.listTools(for: client.scopes).map { $0.toJSONValue() }
            rpcResponse = Self.rpcResult(id: idValue, result: .object(["tools": .array(visible)]))

        case "tools/call":
            let toolName = params["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !toolName.isEmpty else {
                rpcResponse = Self.rpcError(id: idValue, code: -32602, message: "Missing tool name")
                break
            }
            let argsValue = params["arguments"] ?? .object([:])
            let ctx = McpCallContext(
                clientId: client.clientId,
                clientName: client.clientName,
                grantedScopes: client.scopes
            )
            do {
                let result = try await toolRegistry.callTool(name: toolName, arguments: argsValue, context: ctx)
                diagnostics.record(.mcpToolExecuted, service: .openMcp, code: toolName)
                rpcResponse = Self.rpcResult(id: idValue, result: .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(result.contentText),
                        ]),
                    ]),
                    "isError": .bool(result.isError),
                ]))
            } catch OpenMcpToolRegistryError.unknownTool(let missing) {
                rpcResponse = Self.rpcError(
                    id: idValue,
                    code: -32602,
                    message: "Unknown tool: \(missing). Call tools/list to inspect available tools."
                )
            } catch OpenMcpToolRegistryError.forbidden(let tool, let scope) {
                diagnostics.record(.mcpScopeDenied, service: .openMcp, httpStatus: 403, code: tool, reason: scope.wire)
                rpcResponse = Self.rpcError(
                    id: idValue,
                    code: -32003,
                    message: "Forbidden: tool '\(tool)' requires scope '\(scope.wire)', which is not granted to this client."
                )
            } catch OpenMcpToolRegistryError.writesPaused {
                let busyBody = OpenMcpJSONValue.object([
                    "error": .string("SERVER_BUSY"),
                    "code": .string("WRITES_PAUSED"),
                    "message": .string("Server writes are temporarily paused during backup or lifecycle transition."),
                ]).encodeString()
                return .json(statusCode: 503, string: busyBody, extraHeaders: responseHeaders)
            } catch {
                rpcResponse = Self.rpcResult(id: idValue, result: .object([
                    "content": .array([
                        .object([
                            "type": .string("text"),
                            "text": .string(OpenMcpJSONValue.object([
                                "status": .string("error"),
                                "message": .string(String(describing: error)),
                            ]).encodeString()),
                        ]),
                    ]),
                    "isError": .bool(true),
                ]))
            }

        case "resources/list":
            let resources: OpenMcpJSONValue = .array([
                .object([
                    "uri": .string(OpenMcpProtocol.resourceEvents),
                    "name": .string("OpenHOYI Business Events"),
                    "description": .string(
                        "Sequenced stream of completed shots (shot.completed), brew note updates (shot.updated), " +
                        "reverted shots (shot.reverted), proposal resolutions (proposal.resolved), " +
                        "denoised device connectivity changes (device.online, device.offline), " +
                        "and machine alarm transitions (alarm.raised, alarm.cleared). Supports SSE Last-Event-ID replay."
                    ),
                    "mimeType": .string("application/json"),
                ]),
                .object([
                    "uri": .string(OpenMcpProtocol.resourceTelemetryLive),
                    "name": .string("OpenHOYI Live Telemetry"),
                    "description": .string(
                        "Throttled ~1 Hz live machine & scale telemetry stream with denoised connection/sleep status, " +
                        "pressure, flow, water, compensated temperature, weight, brewing state, and structured machine alarms."
                    ),
                    "mimeType": .string("application/json"),
                ]),
            ])
            rpcResponse = Self.rpcResult(id: idValue, result: .object(["resources": resources]))

        case "resources/read":
            let uri = params["uri"]?.stringValue ?? ""
            switch uri {
            case OpenMcpProtocol.resourceEvents:
                let latestSeq = await eventLog.latestSeq()
                let recent = await eventLog.latest(limit: 30)
                let text = OpenMcpJSONValue.object([
                    "latestSeq": .int(latestSeq),
                    "events": .array(recent.map { $0.toJSONValue() }),
                ]).encodeString()
                rpcResponse = Self.rpcResult(id: idValue, result: .object([
                    "contents": .array([
                        .object([
                            "uri": .string(uri),
                            "mimeType": .string("application/json"),
                            "text": .string(text),
                        ]),
                    ]),
                ]))
            case OpenMcpProtocol.resourceTelemetryLive:
                let text = await toolRegistry.buildLiveTelemetryJSON()
                rpcResponse = Self.rpcResult(id: idValue, result: .object([
                    "contents": .array([
                        .object([
                            "uri": .string(uri),
                            "mimeType": .string("application/json"),
                            "text": .string(text),
                        ]),
                    ]),
                ]))
            default:
                rpcResponse = Self.rpcError(id: idValue, code: -32602, message: "Unknown resource URI: \(uri)")
            }

        case "resources/subscribe":
            let uri = params["uri"]?.stringValue ?? ""
            var sess: McpSession
            if let existing = activeSession {
                sess = existing
            } else {
                sess = await createSession(for: client)
                responseHeaders[OpenMcpProtocol.headerSessionId] = sess.sessionId
            }
            switch uri {
            case OpenMcpProtocol.resourceEvents:
                sess.subscribeEvents = true
                sessions[sess.sessionId] = sess
                await sseHub.updateSessionSubscriptions(
                    sessionId: sess.sessionId,
                    subscribeEvents: sess.subscribeEvents,
                    subscribeTelemetry: sess.subscribeTelemetry
                )
                rpcResponse = Self.rpcResult(id: idValue, result: .object(["subscribed": .string(uri)]))
            case OpenMcpProtocol.resourceTelemetryLive:
                sess.subscribeTelemetry = true
                sessions[sess.sessionId] = sess
                await sseHub.updateSessionSubscriptions(
                    sessionId: sess.sessionId,
                    subscribeEvents: sess.subscribeEvents,
                    subscribeTelemetry: sess.subscribeTelemetry
                )
                rpcResponse = Self.rpcResult(id: idValue, result: .object(["subscribed": .string(uri)]))
            default:
                rpcResponse = Self.rpcError(id: idValue, code: -32602, message: "Unknown resource URI: \(uri)")
            }

        case "resources/unsubscribe":
            let uri = params["uri"]?.stringValue ?? ""
            if var sess = activeSession {
                if uri == OpenMcpProtocol.resourceEvents {
                    sess.subscribeEvents = false
                } else if uri == OpenMcpProtocol.resourceTelemetryLive {
                    sess.subscribeTelemetry = false
                }
                sessions[sess.sessionId] = sess
                await sseHub.updateSessionSubscriptions(
                    sessionId: sess.sessionId,
                    subscribeEvents: sess.subscribeEvents,
                    subscribeTelemetry: sess.subscribeTelemetry
                )
            }
            rpcResponse = Self.rpcResult(id: idValue, result: .object(["unsubscribed": .string(uri)]))

        default:
            rpcResponse = Self.rpcError(id: idValue, code: -32601, message: "Method not found: \(method)")
        }

        return .json(statusCode: 200, string: rpcResponse.encodeString(), extraHeaders: responseHeaders)
    }

    // MARK: - Session LRU & TTL

    private func createSession(for client: OpenMcpClientStore.ClientRecord) async -> McpSession {
        let now = clock()
        pruneIdleSessions(now: now)
        while sessions.count >= OpenMcpProtocol.maxSessions {
            guard let oldest = sessions.values.min(by: { $0.lastActiveAtMs < $1.lastActiveAtMs }) else { break }
            sessions.removeValue(forKey: oldest.sessionId)
            await sseHub.closeSession(sessionId: oldest.sessionId)
        }
        let sid = UUID().uuidString.lowercased()
        let session = McpSession(
            sessionId: sid,
            clientId: client.clientId,
            clientName: client.clientName,
            createdAtMs: now,
            lastActiveAtMs: now,
            subscribeEvents: true,
            subscribeTelemetry: false
        )
        sessions[sid] = session
        return session
    }

    private func pruneIdleSessions(now: Int64) {
        let expiredIds = sessions.values
            .filter { now - $0.lastActiveAtMs > OpenMcpProtocol.sessionIdleTTLMs }
            .map(\.sessionId)
        guard !expiredIds.isEmpty else { return }
        for sid in expiredIds {
            sessions.removeValue(forKey: sid)
            let hub = self.sseHub
            Task {
                await hub.closeSession(sessionId: sid)
            }
        }
    }

    // MARK: - JSON-RPC & Client Config Helpers

    private static let corsHeaders: [String: String] = [
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "GET, POST, DELETE, OPTIONS",
        "Access-Control-Allow-Headers": "Content-Type, Authorization, Mcp-Session-Id, Last-Event-ID, Accept",
        "Access-Control-Expose-Headers": "Mcp-Session-Id",
    ]

    private static func rpcResult(id: OpenMcpJSONValue, result: OpenMcpJSONValue) -> OpenMcpJSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result,
        ])
    }

    private static func rpcError(id: OpenMcpJSONValue, code: Int64, message: String) -> OpenMcpJSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .int(code),
                "message": .string(message),
            ]),
        ])
    }

    /// Generates a standard Streamable HTTP `mcpServers.openhoyi` client JSON configuration snippet.
    public static func buildStandardMcpConfigJSON(
        host: String,
        port: UInt16,
        bearerToken: String,
        serverKey: String = "openhoyi"
    ) -> String {
        let url = "http://\(host):\(port)\(OpenMcpProtocol.mcpPath)"
        let root: OpenMcpJSONValue = .object([
            "mcpServers": .object([
                serverKey: .object([
                    "type": .string("http"),
                    "url": .string(url),
                    "headers": .object([
                        "Authorization": .string("Bearer \(bearerToken)"),
                    ]),
                ]),
            ]),
        ])
        return root.encodeString(prettyPrinted: true)
    }
}
