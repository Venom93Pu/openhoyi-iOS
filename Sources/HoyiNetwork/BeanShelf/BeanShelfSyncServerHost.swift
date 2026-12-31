import Foundation
import HoyiData

/// Active 6-digit BeanShelf pairing PIN and its expiration epoch timestamp (ms).
public struct BeanShelfActivePinInfo: Equatable, Hashable, Sendable {
    public let pin: String
    public let expiresAtMs: Int64

    public init(pin: String, expiresAtMs: Int64) {
        self.pin = pin
        self.expiresAtMs = expiresAtMs
    }
}

/// UI-observable pending manual approval request queued by a PIN-less `POST /v1/pair/request`.
public struct BeanShelfPendingPairRequest: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { pairSessionId }

    public let pairSessionId: String
    public let clientId: String
    public let clientAppId: String
    public let clientVersionName: String
    public let clientDeviceName: String
    public let confirmationPin: String
    public let createdAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        pairSessionId: String,
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String,
        confirmationPin: String,
        createdAtMs: Int64,
        expiresAtMs: Int64
    ) {
        self.pairSessionId = pairSessionId
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientVersionName = clientVersionName
        self.clientDeviceName = clientDeviceName
        self.confirmationPin = confirmationPin
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }
}

/// UI-safe summary of a paired BeanShelf peer (strictly omits raw `authToken`).
public struct BeanShelfPairedPeerInfo: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { clientId }

    public let clientId: String
    public let clientAppId: String
    public let clientVersionName: String
    public let clientDeviceName: String
    public let pairedAtMs: Int64
    public let lastConnectedAtMs: Int64
    public let lastSyncMs: Int64
    public let lastSyncSummary: String

    public init(
        clientId: String,
        clientAppId: String,
        clientVersionName: String,
        clientDeviceName: String,
        pairedAtMs: Int64,
        lastConnectedAtMs: Int64,
        lastSyncMs: Int64,
        lastSyncSummary: String
    ) {
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientVersionName = clientVersionName
        self.clientDeviceName = clientDeviceName
        self.pairedAtMs = pairedAtMs
        self.lastConnectedAtMs = lastConnectedAtMs
        self.lastSyncMs = lastSyncMs
        self.lastSyncSummary = lastSyncSummary
    }
}

/// Bounded in-memory diagnostic log entry displayed in BeanShelf UI (zero secrets).
public struct BeanShelfSyncLogEntry: Equatable, Hashable, Identifiable, Sendable {
    public let id: UUID
    public let timestampMs: Int64
    public let level: String
    public let message: String

    public init(id: UUID = UUID(), timestampMs: Int64, level: String, message: String) {
        self.id = id
        self.timestampMs = timestampMs
        self.level = level
        self.message = message
    }
}

/// Consolidated read-only host snapshot consumed by `LanEcosystemCoordinator` and `BeanShelfSyncPaneView`.
public struct BeanShelfHostSnapshot: Equatable, Sendable {
    public let serverId: String
    public let wireIdentity: LanWireIdentity
    public let acceptingWrites: Bool
    public let inFlightWriteCount: Int
    public let activePin: BeanShelfActivePinInfo?
    public let pendingPairRequests: [BeanShelfPendingPairRequest]
    public let pairedPeers: [BeanShelfPairedPeerInfo]
    public let lastSyncAtMs: Int64
    public let lastSyncSummary: String
    public let recentLogs: [BeanShelfSyncLogEntry]

    public init(
        serverId: String,
        wireIdentity: LanWireIdentity,
        acceptingWrites: Bool,
        inFlightWriteCount: Int,
        activePin: BeanShelfActivePinInfo?,
        pendingPairRequests: [BeanShelfPendingPairRequest],
        pairedPeers: [BeanShelfPairedPeerInfo],
        lastSyncAtMs: Int64,
        lastSyncSummary: String,
        recentLogs: [BeanShelfSyncLogEntry]
    ) {
        self.serverId = serverId
        self.wireIdentity = wireIdentity
        self.acceptingWrites = acceptingWrites
        self.inFlightWriteCount = inFlightWriteCount
        self.activePin = activePin
        self.pendingPairRequests = pendingPairRequests
        self.pairedPeers = pairedPeers
        self.lastSyncAtMs = lastSyncAtMs
        self.lastSyncSummary = lastSyncSummary
        self.recentLogs = recentLogs
    }
}

/// Pure Swift 6 actor hosting all 9 BeanShelf LAN Sync HTTP endpoints, pairing PIN/approval state
/// machine, HMAC-SHA256 + clock-skew + 4096-entry nonce replay guard, dual `clientId`+`IP`
/// brute-force lockout, async FIFO serial `syncTxLock`, and backup/background write-drain barrier.
public actor BeanShelfSyncServerHost {
    private static let maxRecentLogs = 50

    private struct PairSessionRecord: Sendable {
        let request: BeanShelfPendingPairRequest
        var status: String
        var pendingTokenDelivery: String?
        var tokenDelivered: Bool
    }

    private let backend: BeanShelfSyncBackend
    private let secretsStore: BeanSyncSecretsStore
    private let linkStore: BeanSyncLinkStore
    private let identityProvider: @Sendable () async -> LanWireIdentity
    private let serverVersionName: String
    private let clock: @Sendable () -> Int64
    private let diagnostics: LanDiagnosticRecorder
    private let onStateChanged: (@Sendable () async -> Void)?
    private var fullSyncDelegate: (any LanFullSyncServerDelegate)?

    private var nonceCache = NonceCache()
    private var rateLimiter = PinRateLimiter()
    private var pairSessions: [String: PairSessionRecord] = [:]
    private var pairSessionOrder: [String] = []
    private var activePin: String?
    private var activePinExpiresAtMs: Int64 = 0
    private var recentLogs: [BeanShelfSyncLogEntry] = []

    // Serial async transaction lock (`syncTxLock`) across `/v1/sync/*` mutations
    private var syncTxBusy = false
    private var syncTxWaiters: [CheckedContinuation<Void, Never>] = []

    // Write-pause & graceful drain barrier for backup export/restore and background transition
    public private(set) var acceptingWrites: Bool = true
    public private(set) var inFlightWriteCount: Int = 0
    private var drainWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    public init(
        backend: BeanShelfSyncBackend,
        secretsStore: BeanSyncSecretsStore,
        linkStore: BeanSyncLinkStore,
        identityProvider: @escaping @Sendable () async -> LanWireIdentity,
        serverVersionName: String = "1.0.0",
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder(),
        onStateChanged: (@Sendable () async -> Void)? = nil,
        fullSyncDelegate: (any LanFullSyncServerDelegate)? = nil
    ) {
        self.backend = backend
        self.secretsStore = secretsStore
        self.linkStore = linkStore
        self.identityProvider = identityProvider
        self.serverVersionName = serverVersionName
        self.clock = clock
        self.diagnostics = diagnostics
        self.onStateChanged = onStateChanged
        self.fullSyncDelegate = fullSyncDelegate
    }

    /// Attaches or clears the optional LAN full cross-device sync delegate (`/v1/full-sync/*`).
    public func setFullSyncDelegate(_ delegate: (any LanFullSyncServerDelegate)?) {
        self.fullSyncDelegate = delegate
    }

    /// Returns a `Sendable` handler closure ready to pass into `HoyiNWHTTPServer(config:handler:)`.
    public func makeRequestHandler() -> HoyiNWHTTPServer.RequestHandler {
        { [self] request in
            await self.handle(request)
        }
    }

    // MARK: - Write-Pause & Drain Barrier (Wave 3 Coordinator API)

    /// Enables or pauses inbound `/v1/sync/*` writes. While `false`, new sync requests receive `503`.
    public func setAcceptingWrites(_ accepting: Bool) {
        acceptingWrites = accepting
    }

    /// Suspends until `inFlightWriteCount == 0` or `timeoutMs` elapses. Returns `true` if cleanly drained.
    public func waitForInFlightWritesToDrain(timeoutMs: Int64 = 15_000) async -> Bool {
        if inFlightWriteCount == 0 {
            return true
        }
        let waiterId = UUID()
        return await withCheckedContinuation { continuation in
            if inFlightWriteCount == 0 {
                continuation.resume(returning: true)
                return
            }
            drainWaiters[waiterId] = continuation
            let delayMs = max(1, timeoutMs)
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(delayMs))
                await self?.completeDrainWaiter(id: waiterId, drained: false)
            }
        }
    }

    /// Clears transient in-memory runtime state (PIN, pending sessions, nonces, lockouts, active sync sessions).
    /// Call on server stop or `.live <-> .mock` sandbox switch.
    public func resetRuntimeState() async {
        activePin = nil
        activePinExpiresAtMs = 0
        pairSessions.removeAll()
        pairSessionOrder.removeAll()
        nonceCache.clear()
        rateLimiter.clearAll()
        await backend.resetActiveSessions()
        await fullSyncDelegate?.resetTransientUploads()
    }

    // MARK: - PIN & Interactive Pairing Controls (Wave 3 UI API)

    /// Returns the active 6-digit PIN, rotating a fresh 60s PIN if absent or expired.
    @discardableResult
    public func ensureActivePin() -> BeanShelfActivePinInfo {
        let now = clock()
        if let pin = activePin, now < activePinExpiresAtMs {
            return BeanShelfActivePinInfo(pin: pin, expiresAtMs: activePinExpiresAtMs)
        }
        return rotatePin()
    }

    /// Forces generation of a brand-new 6-digit pairing PIN valid for 60 seconds.
    @discardableResult
    public func rotatePin() -> BeanShelfActivePinInfo {
        let now = clock()
        let fresh = SyncSigner.generatePin()
        activePin = fresh
        activePinExpiresAtMs = now + SyncProtocol.pairPinTTLMs
        return BeanShelfActivePinInfo(pin: fresh, expiresAtMs: activePinExpiresAtMs)
    }

    /// Returns the active PIN if still within its 60s TTL, else `nil`.
    public func activePinIfValid() -> BeanShelfActivePinInfo? {
        let now = clock()
        guard let pin = activePin, now < activePinExpiresAtMs else { return nil }
        return BeanShelfActivePinInfo(pin: pin, expiresAtMs: activePinExpiresAtMs)
    }

    /// Returns currently pending manual pairing approval requests (pruning expired sessions first).
    public func pendingPairRequests() -> [BeanShelfPendingPairRequest] {
        _ = pruneExpiredPairSessions(nowMs: clock())
        return buildPendingList()
    }

    /// Approves a pending pairing session, persists the new HMAC token in `BeanSyncSecretsStore`,
    /// and stages it for one-shot delivery on the client's next `/v1/pair/poll`.
    public func approvePairing(pairSessionId: String) async throws -> BeanSyncPairedDevice? {
        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)
        guard var session = pairSessions[pairSessionId],
              session.status == SyncProtocol.pairStatusPending else {
            return nil
        }

        let token = SyncSigner.generateAuthToken()
        let device = BeanSyncPairedDevice(
            clientId: session.request.clientId,
            clientAppId: session.request.clientAppId,
            clientVersionName: session.request.clientVersionName,
            clientDeviceName: session.request.clientDeviceName,
            authToken: token,
            pairedAtMs: now,
            lastConnectedAtMs: now
        )
        try await secretsStore.savePairedDevice(device)

        session.status = SyncProtocol.pairStatusApproved
        session.pendingTokenDelivery = token
        session.tokenDelivered = false
        pairSessions[pairSessionId] = session
        rateLimiter.clear(clientId: session.request.clientId)

        let label = device.clientDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? device.clientId
            : device.clientDeviceName
        appendLog(level: "INFO", message: "已配对设备：\(label)")
        await onStateChanged?()
        return device
    }

    /// Rejects a pending pairing session and counts a failure against that `clientId`.
    public func rejectPairing(pairSessionId: String) async -> Bool {
        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)
        guard var session = pairSessions[pairSessionId],
              session.status == SyncProtocol.pairStatusPending else {
            return false
        }
        session.status = SyncProtocol.pairStatusRejected
        pairSessions[pairSessionId] = session
        rateLimiter.recordClientFailure(clientId: session.request.clientId, nowMs: now)
        await onStateChanged?()
        return true
    }

    /// Revokes a paired peer: wipes its HMAC token from `BeanSyncSecretsStore` and unlinks its cursor
    /// from `BeanSyncLinkStore` so subsequent sync attempts fail closed with `401 UNAUTHORIZED`.
    @discardableResult
    public func revokePeer(peerId: String) async throws -> Bool {
        let removed = try await secretsStore.unpairDevice(clientId: peerId)
        if removed {
            try? await linkStore.unlinkPeer(peerId: peerId)
            rateLimiter.clear(clientId: peerId)
            appendLog(level: "INFO", message: "已解除配对设备：\(peerId)")
            await onStateChanged?()
        }
        return removed
    }

    /// Returns UI-safe summaries of all paired peers (never exposing raw HMAC tokens).
    public func pairedPeers() async -> [BeanShelfPairedPeerInfo] {
        let devices = await secretsStore.pairedDevices()
        var out: [BeanShelfPairedPeerInfo] = []
        out.reserveCapacity(devices.count)
        for dev in devices {
            let cursor = await linkStore.peerCursor(peerId: dev.clientId)
            let name = dev.clientDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? dev.clientId
                : dev.clientDeviceName
            out.append(BeanShelfPairedPeerInfo(
                clientId: dev.clientId,
                clientAppId: dev.clientAppId,
                clientVersionName: dev.clientVersionName,
                clientDeviceName: name,
                pairedAtMs: dev.pairedAtMs,
                lastConnectedAtMs: dev.lastConnectedAtMs,
                lastSyncMs: cursor.lastSyncMs,
                lastSyncSummary: cursor.lastSyncSummary
            ))
        }
        return out
    }

    /// Encodes an offline `openhoyi://sync-pair?...` QR URI for the current bound LAN address & port.
    public func pairingQRURI(host: String, port: UInt16, ensurePin: Bool = false) async throws -> String {
        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        let pin = ensurePin ? ensureActivePin().pin : (activePinIfValid()?.pin ?? "")
        let payload = SyncPairingQRPayload(
            protocolVersion: SyncProtocol.protocolVersion,
            host: host,
            port: port,
            pin: pin,
            serverId: serverId,
            wireIdentity: identity
        )
        return try SyncPairingQRCodec.encode(payload)
    }

    /// Returns a consolidated snapshot for `LanEcosystemCoordinator` and SwiftUI panes.
    public func snapshot() async -> BeanShelfHostSnapshot {
        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        let pending = pendingPairRequests()
        let peers = await pairedPeers()
        let cursors = await linkStore.allPeerCursors()
        let latestCursor = cursors.max(by: { $0.lastSyncMs < $1.lastSyncMs })
        return BeanShelfHostSnapshot(
            serverId: serverId,
            wireIdentity: identity,
            acceptingWrites: acceptingWrites,
            inFlightWriteCount: inFlightWriteCount,
            activePin: activePinIfValid(),
            pendingPairRequests: pending,
            pairedPeers: peers,
            lastSyncAtMs: latestCursor?.lastSyncMs ?? 0,
            lastSyncSummary: latestCursor?.lastSyncSummary ?? "",
            recentLogs: recentLogs
        )
    }

    // MARK: - HTTP Router (9 Endpoints)

    public func handle(_ request: HTTPRequest) async -> HTTPAction {
        let response = await route(request)
        return .response(response)
    }

    public func route(_ request: HTTPRequest) async -> HTTPResponse {
        do {
            if request.method == "GET" && request.path == SyncProtocol.pathHello {
                return try await handleHello(request)
            }
            if request.method == "POST" && request.path == SyncProtocol.pathPairRequest {
                return try await handlePairRequest(request)
            }
            if (request.method == "POST" || request.method == "GET") && request.path == SyncProtocol.pathPairPoll {
                return try await handlePairPoll(request)
            }
            if request.method == "POST" && request.path.hasPrefix("/v1/sync/") {
                return try await handleAuthenticatedSync(request)
            }
            if request.method == "POST" && request.path.hasPrefix("/v1/full-sync/") {
                return try await handleAuthenticatedFullSync(request)
            }
            return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: "Unknown endpoint: \(request.path)")
        } catch is DecodingError {
            return errorResponse(statusCode: 400, code: SyncProtocol.errBadRequest, message: "Invalid JSON payload")
        } catch {
            return errorResponse(statusCode: 500, code: SyncProtocol.errInternal, message: "Internal sync error")
        }
    }

    // MARK: - Endpoint Handlers

    private func handleHello(_ request: HTTPRequest) async throws -> HTTPResponse {
        let identity = await identityProvider()
        let serverId = await secretsStore.serverId()
        let clientId = request.header(SyncProtocol.headerClientId) ?? ""
        let paired: Bool
        if !clientId.isEmpty, let token = await secretsStore.authToken(for: clientId), !token.isEmpty {
            paired = true
        } else {
            paired = false
        }

        var capabilities = SyncProtocol.defaultCapabilities
        if fullSyncDelegate != nil {
            capabilities.append(LanFullSyncProtocol.capabilityFullSyncV1)
        }

        let payload = HelloResponse(
            protocolVersion: SyncProtocol.protocolVersion,
            minCompatibleVersion: SyncProtocol.minCompatibleVersion,
            serverId: serverId,
            serverAppId: identity.serverAppId,
            serverBuildType: identity.serverBuildType,
            serverVersionName: serverVersionName,
            deviceName: identity.displayName,
            serverTimeMs: clock(),
            capabilities: capabilities,
            requiresPairing: true,
            pairedWithClient: paired
        )
        return .json(statusCode: 200, data: try SyncDTOCodec.encode(payload))
    }

    private func handlePairRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body
        let pairReq = try SyncDTOCodec.decode(PairRequest.self, from: bodyData)
        guard !pairReq.clientId.isEmpty, pairReq.clientId.count <= 128 else {
            return errorResponse(statusCode: 400, code: SyncProtocol.errBadRequest, message: "Invalid clientId")
        }

        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)

        let retrySec = rateLimiter.lockedRetryAfterSeconds(
            clientId: pairReq.clientId,
            remoteAddress: request.remoteAddress,
            nowMs: now
        )
        if retrySec > 0 {
            diagnostics.record(.syncPairLocked, service: .beanShelf, httpStatus: 429, code: SyncProtocol.errRateLimited)
            let resp = PairResponse(
                status: SyncProtocol.pairStatusRateLimited,
                authToken: nil,
                message: "Too many failed pairing attempts",
                retryAfterSeconds: retrySec
            )
            return .json(
                statusCode: 429,
                data: try SyncDTOCodec.encode(resp),
                extraHeaders: ["Retry-After": String(retrySec)]
            )
        }

        if let providedPin = pairReq.pin?.trimmingCharacters(in: .whitespacesAndNewlines), !providedPin.isEmpty {
            let valid = activePin != nil
                && now < activePinExpiresAtMs
                && SyncSigner.constantTimeEquals(activePin ?? "", providedPin)

            if valid {
                let token = SyncSigner.generateAuthToken()
                activePin = nil
                activePinExpiresAtMs = 0
                rateLimiter.clear(clientId: pairReq.clientId, remoteAddress: request.remoteAddress)

                let device = BeanSyncPairedDevice(
                    clientId: pairReq.clientId,
                    clientAppId: pairReq.clientAppId,
                    clientVersionName: pairReq.clientVersionName,
                    clientDeviceName: pairReq.clientDeviceName,
                    authToken: token,
                    pairedAtMs: now,
                    lastConnectedAtMs: now
                )
                try await secretsStore.savePairedDevice(device)

                let label = device.clientDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? device.clientId
                    : device.clientDeviceName
                appendLog(level: "INFO", message: "已配对设备：\(label)")
                await onStateChanged?()

                let resp = PairResponse(
                    pairSessionId: "ps-\(UUID().uuidString.lowercased())",
                    status: SyncProtocol.pairStatusApproved,
                    expiresInSeconds: 0,
                    authToken: token
                )
                return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))
            } else {
                let outcome = rateLimiter.recordFailure(
                    clientId: pairReq.clientId,
                    remoteAddress: request.remoteAddress,
                    nowMs: now
                )
                if outcome.locked {
                    diagnostics.record(.syncPairLocked, service: .beanShelf, httpStatus: 429, code: SyncProtocol.errRateLimited)
                    let resp = PairResponse(
                        status: SyncProtocol.pairStatusRateLimited,
                        authToken: nil,
                        message: "Locked",
                        retryAfterSeconds: outcome.retryAfterSeconds
                    )
                    return .json(
                        statusCode: 429,
                        data: try SyncDTOCodec.encode(resp),
                        extraHeaders: ["Retry-After": String(outcome.retryAfterSeconds)]
                    )
                } else {
                    diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 403, code: SyncProtocol.pairStatusRejected)
                    let resp = PairResponse(
                        status: SyncProtocol.pairStatusRejected,
                        authToken: nil,
                        message: "Invalid PIN"
                    )
                    return .json(statusCode: 403, data: try SyncDTOCodec.encode(resp))
                }
            }
        } else {
            let pinInfo = ensureActivePin()
            let sid = "ps-\(UUID().uuidString.lowercased())"
            let expiresAt = now + SyncProtocol.pairPinTTLMs
            let pendingReq = BeanShelfPendingPairRequest(
                pairSessionId: sid,
                clientId: pairReq.clientId,
                clientAppId: pairReq.clientAppId,
                clientVersionName: pairReq.clientVersionName,
                clientDeviceName: pairReq.clientDeviceName,
                confirmationPin: pinInfo.pin,
                createdAtMs: now,
                expiresAtMs: expiresAt
            )
            pairSessions[sid] = PairSessionRecord(
                request: pendingReq,
                status: SyncProtocol.pairStatusPending,
                pendingTokenDelivery: nil,
                tokenDelivered: false
            )
            pairSessionOrder.append(sid)
            await onStateChanged?()

            let resp = PairResponse(
                pairSessionId: sid,
                status: SyncProtocol.pairStatusPending,
                expiresInSeconds: Int(max(1, (expiresAt - now) / 1_000)),
                authToken: nil
            )
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))
        }
    }

    private func handlePairPoll(_ request: HTTPRequest) async throws -> HTTPResponse {
        let clientId: String
        let pairSessionId: String
        if request.method == "POST" && !request.body.isEmpty {
            let pollReq = try SyncDTOCodec.decode(PairPollRequest.self, from: request.body)
            clientId = pollReq.clientId
            pairSessionId = pollReq.pairSessionId
        } else {
            clientId = request.queryValue("clientId") ?? ""
            pairSessionId = request.queryValue("pairSessionId") ?? ""
        }

        guard !clientId.isEmpty, !pairSessionId.isEmpty else {
            return errorResponse(statusCode: 400, code: SyncProtocol.errBadRequest, message: "clientId and pairSessionId required")
        }

        let now = clock()
        let expiredAny = pruneExpiredPairSessions(nowMs: now)

        var resp = PairResponse(pairSessionId: pairSessionId, status: SyncProtocol.pairStatusExpired, authToken: nil)
        if var session = pairSessions[pairSessionId], session.request.clientId == clientId {
            resp.status = session.status
            if session.status == SyncProtocol.pairStatusPending {
                resp.expiresInSeconds = Int(max(0, (session.request.expiresAtMs - now) / 1_000))
            } else if session.status == SyncProtocol.pairStatusApproved && !session.tokenDelivered {
                // One-shot delivery: hand out authToken once, then wipe immediately.
                resp.authToken = session.pendingTokenDelivery
                session.pendingTokenDelivery = nil
                session.tokenDelivered = true
                pairSessions[pairSessionId] = session
            }
        }

        if expiredAny {
            await onStateChanged?()
        }
        return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))
    }

    private enum AuthCheckResult {
        case authenticated(String)
        case rejected(HTTPResponse)
    }

    private func authenticateAndConsumeNonce(_ request: HTTPRequest) async -> AuthCheckResult {
        guard let clientId = request.header(SyncProtocol.headerClientId), !clientId.isEmpty,
              let tsRaw = request.header(SyncProtocol.headerTimestampMs),
              let nonce = request.header(SyncProtocol.headerNonce),
              let signature = request.header(SyncProtocol.headerSignature) else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errUnauthorized, reason: "missing_headers")
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errUnauthorized, message: "Missing authentication headers"))
        }

        guard let timestampMs = Int64(tsRaw.trimmingCharacters(in: .whitespaces)) else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errUnauthorized, reason: "bad_timestamp")
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errUnauthorized, message: "Invalid timestamp header"))
        }

        let now = clock()
        guard SyncSigner.isTimestampWithinWindow(requestTimestampMs: timestampMs, nowMs: now) else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errClockSkew)
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errClockSkew, message: "Clock skew exceeds 5 minutes"))
        }

        guard let authToken = await secretsStore.authToken(for: clientId), !authToken.isEmpty else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errUnauthorized, reason: "unpaired")
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errUnauthorized, message: "Client is not paired"))
        }

        guard SyncSigner.verifyRequest(
            authToken: authToken,
            method: request.method,
            path: request.path,
            timestampMs: timestampMs,
            nonce: nonce,
            body: request.body,
            providedSignatureHex: signature
        ) else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errUnauthorized, reason: "bad_hmac")
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errUnauthorized, message: "Invalid HMAC signature"))
        }

        // Reject cleanly with 503 BEFORE consuming the nonce if backup/background drain paused writes.
        guard acceptingWrites else {
            return .rejected(errorResponse(
                statusCode: 503,
                code: SyncProtocol.errServiceUnavailable,
                message: "Sync writes temporarily paused",
                retryAfterSeconds: 2
            ))
        }

        guard nonceCache.checkAndRecord(clientId: clientId, nonce: nonce, nowMs: now) else {
            diagnostics.record(.syncAuthFailed, service: .beanShelf, httpStatus: 401, code: SyncProtocol.errReplayNonce)
            return .rejected(errorResponse(statusCode: 401, code: SyncProtocol.errReplayNonce, message: "Replayed or invalid nonce"))
        }

        return .authenticated(clientId)
    }

    private func handleAuthenticatedSync(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard SyncProtocol.syncPaths.contains(request.path) else {
            return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: "Unknown endpoint: \(request.path)")
        }

        let clientId: String
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated(let id):
            clientId = id
        case .rejected(let errResp):
            return errResp
        }

        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body

        inFlightWriteCount += 1
        defer { releaseInFlightWrite() }

        await acquireSyncTxLock()
        defer { releaseSyncTxLock() }

        guard acceptingWrites else {
            return errorResponse(
                statusCode: 503,
                code: SyncProtocol.errServiceUnavailable,
                message: "Sync writes temporarily paused",
                retryAfterSeconds: 2
            )
        }

        switch request.path {
        case SyncProtocol.pathSessionBegin:
            let req = try SyncDTOCodec.decode(SessionBeginRequest.self, from: bodyData)
            let out = try await backend.beginSession(clientId: clientId, request: req)
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(out))

        case SyncProtocol.pathReconcileLinks:
            let req = try SyncDTOCodec.decode(ReconcileLinksRequest.self, from: bodyData)
            let out = try await backend.reconcileLinks(clientId: clientId, request: req)
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(out))

        case SyncProtocol.pathSyncBeans:
            let req = try SyncDTOCodec.decode(SyncBeansRequest.self, from: bodyData)
            let out = try await backend.syncBeans(clientId: clientId, request: req)
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(out))

        case SyncProtocol.pathSyncLedger:
            let req = try SyncDTOCodec.decode(SyncLedgerRequest.self, from: bodyData)
            let out = try await backend.syncLedger(clientId: clientId, request: req)
            for warning in out.warnings {
                appendLog(level: "WARN", message: "库存并发保底对齐(\(warning.linkId)): \(warning.message)")
            }
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(out))

        case SyncProtocol.pathSyncBrews:
            let req = try SyncDTOCodec.decode(SyncBrewsRequest.self, from: bodyData)
            let out = try await backend.syncBrews(clientId: clientId, request: req)
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(out))

        case SyncProtocol.pathSessionCommit:
            let req = try SyncDTOCodec.decode(SessionCommitRequest.self, from: bodyData)
            let outcome = try await backend.commitSession(clientId: clientId, request: req)
            appendLog(level: "INFO", message: "与 \(outcome.deviceLabel) 同步完成：\(outcome.summary)")
            diagnostics.record(.syncCommitted, service: .beanShelf, httpStatus: 200)
            await onStateChanged?()
            return .json(statusCode: 200, data: try SyncDTOCodec.encode(outcome.response))

        default:
            return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: "Unknown endpoint")
        }
    }

    private func handleAuthenticatedFullSync(_ request: HTTPRequest) async throws -> HTTPResponse {
        guard LanFullSyncProtocol.allPaths.contains(request.path) else {
            return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: "Unknown endpoint: \(request.path)")
        }

        let clientId: String
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated(let id):
            clientId = id
        case .rejected(let errResp):
            return errResp
        }

        guard let delegate = fullSyncDelegate else {
            return errorResponse(
                statusCode: 503,
                code: LanFullSyncProtocol.errFullSyncUnavailable,
                message: "Full cross-device sync is not enabled on this host"
            )
        }

        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body

        inFlightWriteCount += 1
        defer { releaseInFlightWrite() }

        await acquireSyncTxLock()
        defer { releaseSyncTxLock() }

        guard acceptingWrites else {
            return errorResponse(
                statusCode: 503,
                code: SyncProtocol.errServiceUnavailable,
                message: "Sync writes temporarily paused",
                retryAfterSeconds: 2
            )
        }

        do {
            switch request.path {
            case LanFullSyncProtocol.pathIndex:
                let req = try SyncDTOCodec.decode(LanFullSyncIndexRequest.self, from: bodyData)
                let resp = try await delegate.buildIndex(clientId: clientId, request: req)
                return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))

            case LanFullSyncProtocol.pathDownload:
                let req = try SyncDTOCodec.decode(LanFullSyncDownloadRequest.self, from: bodyData)
                let file = try await delegate.readFile(clientId: clientId, relativePath: req.path)
                return HTTPResponse(
                    statusCode: 200,
                    contentType: "application/octet-stream",
                    body: file.data,
                    extraHeaders: [LanFullSyncProtocol.headerFileSha256: file.sha256]
                )

            case LanFullSyncProtocol.pathUpload:
                let req = try SyncDTOCodec.decode(LanFullSyncUploadRequest.self, from: bodyData)
                let resp = try await delegate.receiveUploadChunk(clientId: clientId, request: req)
                return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))

            case LanFullSyncProtocol.pathCommit:
                let req = try SyncDTOCodec.decode(LanFullSyncCommitRequest.self, from: bodyData)
                let resp = try await delegate.commit(clientId: clientId, request: req)
                let peerName = (await secretsStore.pairedDevices().first(where: { $0.clientId == clientId })?.clientDeviceName)
                    .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? clientId
                let summaryText = "全量同步完成（杯数 ↓\(resp.summary.shotsDownloaded)，曲线 \(resp.summary.curvesMerged + resp.summary.sequencesMerged)，报告 \(resp.summary.aiReportsMerged)）"
                let existingCursor = await linkStore.peerCursor(peerId: clientId)
                try? await linkStore.commitPeerSync(
                    peerId: clientId,
                    eventSeq: existingCursor.lastEventSeq,
                    brewSeq: existingCursor.lastBrewSeq,
                    syncedAtMs: clock(),
                    summary: summaryText
                )
                appendLog(level: "INFO", message: "与 \(peerName) \(summaryText)")
                diagnostics.record(.syncCommitted, service: .beanShelf, httpStatus: 200)
                await onStateChanged?()
                return .json(statusCode: 200, data: try SyncDTOCodec.encode(resp))

            default:
                return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: "Unknown endpoint")
            }
        } catch let serverErr as LanFullSyncServerError {
            return mapFullSyncError(serverErr)
        }
    }

    private func mapFullSyncError(_ error: LanFullSyncServerError) -> HTTPResponse {
        switch error {
        case .unavailable(let msg):
            return errorResponse(statusCode: 503, code: LanFullSyncProtocol.errFullSyncUnavailable, message: msg, retryAfterSeconds: 2)
        case .mockSandboxForbidden:
            return errorResponse(statusCode: 403, code: LanFullSyncProtocol.errMockForbidden, message: "Mock sandbox cannot run live full sync")
        case .extractionActive:
            return errorResponse(statusCode: 503, code: LanFullSyncProtocol.errExtractionActive, message: "Host is actively brewing", retryAfterSeconds: 3)
        case .badRequest(let msg):
            return errorResponse(statusCode: 400, code: SyncProtocol.errBadRequest, message: msg)
        case .notFound(let msg):
            return errorResponse(statusCode: 404, code: SyncProtocol.errNotFound, message: msg)
        case .payloadTooLarge(let msg):
            return errorResponse(statusCode: 413, code: SyncProtocol.errPayloadTooLarge, message: msg)
        case .checksumMismatch(let msg):
            return errorResponse(statusCode: 400, code: LanFullSyncProtocol.errChecksumMismatch, message: msg)
        case .internalError(let msg):
            return errorResponse(statusCode: 500, code: SyncProtocol.errInternal, message: msg)
        }
    }

    // MARK: - Async Serial Lock & Drain Helpers

    private func acquireSyncTxLock() async {
        if !syncTxBusy {
            syncTxBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            syncTxWaiters.append(continuation)
        }
    }

    private func releaseSyncTxLock() {
        if !syncTxWaiters.isEmpty {
            let next = syncTxWaiters.removeFirst()
            next.resume()
        } else {
            syncTxBusy = false
        }
    }

    private func releaseInFlightWrite() {
        inFlightWriteCount = max(0, inFlightWriteCount - 1)
        if inFlightWriteCount == 0 && !drainWaiters.isEmpty {
            let waiters = Array(drainWaiters.values)
            drainWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(returning: true)
            }
        }
    }

    private func completeDrainWaiter(id: UUID, drained: Bool) {
        if let waiter = drainWaiters.removeValue(forKey: id) {
            waiter.resume(returning: drained)
        }
    }

    // MARK: - Session Pruning, Logging & Error Formatting

    private func pruneExpiredPairSessions(nowMs: Int64) -> Bool {
        var expiredAny = false
        var remainingOrder: [String] = []
        remainingOrder.reserveCapacity(pairSessionOrder.count)

        for sid in pairSessionOrder {
            guard var session = pairSessions[sid] else { continue }
            if session.status == SyncProtocol.pairStatusPending && nowMs >= session.request.expiresAtMs {
                session.status = SyncProtocol.pairStatusExpired
                pairSessions[sid] = session
                expiredAny = true
            }
            if nowMs - session.request.createdAtMs > SyncProtocol.pairLockoutMs {
                pairSessions.removeValue(forKey: sid)
            } else {
                remainingOrder.append(sid)
            }
        }
        pairSessionOrder = remainingOrder
        return expiredAny
    }

    private func buildPendingList() -> [BeanShelfPendingPairRequest] {
        pairSessionOrder.compactMap { sid in
            guard let session = pairSessions[sid],
                  session.status == SyncProtocol.pairStatusPending else {
                return nil
            }
            return session.request
        }
    }

    private func appendLog(level: String, message: String) {
        recentLogs.insert(
            BeanShelfSyncLogEntry(timestampMs: clock(), level: level, message: message),
            at: 0
        )
        if recentLogs.count > Self.maxRecentLogs {
            recentLogs.removeLast(recentLogs.count - Self.maxRecentLogs)
        }
    }

    private func errorResponse(
        statusCode: Int,
        code: String,
        message: String,
        retryAfterSeconds: Int = 0
    ) -> HTTPResponse {
        let payload = SyncErrorResponse(
            errorCode: code,
            message: message,
            serverTimeMs: clock(),
            retryAfterSeconds: retryAfterSeconds
        )
        var headers: [String: String] = [:]
        if retryAfterSeconds > 0 {
            headers["Retry-After"] = String(retryAfterSeconds)
        }
        if let data = try? SyncDTOCodec.encode(payload) {
            return .json(statusCode: statusCode, data: data, extraHeaders: headers)
        }
        return .json(statusCode: statusCode, string: "{\"errorCode\":\"\(code)\"}", extraHeaders: headers)
    }
}
