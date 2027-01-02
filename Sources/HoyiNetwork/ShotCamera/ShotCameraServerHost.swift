import Foundation
import HoyiData

// MARK: - Server Delegate & Capabilities

/// Capabilities advertised by the device hosting `ShotCameraServerHost`.
public struct ShotCameraServerCapabilities: Equatable, Hashable, Sendable {
    public let kind: ShotCameraDeviceKind
    public let mode: ShotCameraCaptureMode
    public let lenses: [String]
    public let supportsTorch: Bool
    public let batteryPercent: Int?

    public init(
        kind: ShotCameraDeviceKind = .iphoneCompanion,
        mode: ShotCameraCaptureMode = .clip,
        lenses: [String] = ["1x"],
        supportsTorch: Bool = true,
        batteryPercent: Int? = nil
    ) {
        self.kind = kind
        self.mode = mode
        self.lenses = lenses
        self.supportsTorch = supportsTorch
        self.batteryPercent = batteryPercent
    }
}

/// Byte slice read from a recorded clip on disk/spool for HTTP `Range` responses.
public struct ShotCameraClipSlice: Equatable, Sendable {
    public let data: Data
    public let totalBytes: Int64
    public let sha256: String
    public let contentType: String

    public init(
        data: Data,
        totalBytes: Int64,
        sha256: String,
        contentType: String = "video/mp4"
    ) {
        self.data = data
        self.totalBytes = totalBytes
        self.sha256 = sha256
        self.contentType = contentType
    }
}

public enum ShotCameraServerDelegateError: Error, Equatable, Sendable {
    case busyRecording(String)
    case notFound(String)
    case rangeNotSatisfiable(totalBytes: Int64)
    case badRequest(String)
    case captureFailed(String)
}

/// Platform camera/spool bridge consumed by `ShotCameraServerHost`.
public protocol ShotCameraServerDelegate: Sendable {
    func currentCapabilities() async -> ShotCameraServerCapabilities
    func captureSnapshot(options: ShotCameraSnapshotOptions) async throws -> Data
    func startLocalClip(request: ShotCameraStartRequest) async throws -> ShotCameraStartResponse
    func stopLocalClip(request: ShotCameraStopRequest) async throws -> ShotCameraStopResponse
    func clipStatus(clipId: String) async -> ShotCameraClipStatusResponse?
    func readClipRange(clipId: String, offset: Int64, length: Int) async throws -> ShotCameraClipSlice
    func deleteClip(clipId: String) async throws -> Bool
}

/// Default placeholder delegate used before a camera capture driver attaches.
public struct UnavailableShotCameraServerDelegate: ShotCameraServerDelegate {
    public init() {}

    public func currentCapabilities() async -> ShotCameraServerCapabilities {
        ShotCameraServerCapabilities(
            kind: .iphoneCompanion,
            mode: .clip,
            lenses: [],
            supportsTorch: false,
            batteryPercent: nil
        )
    }

    public func captureSnapshot(options: ShotCameraSnapshotOptions) async throws -> Data {
        throw ShotCameraServerDelegateError.captureFailed("Camera delegate is not attached")
    }

    public func startLocalClip(request: ShotCameraStartRequest) async throws -> ShotCameraStartResponse {
        throw ShotCameraServerDelegateError.captureFailed("Camera delegate is not attached")
    }

    public func stopLocalClip(request: ShotCameraStopRequest) async throws -> ShotCameraStopResponse {
        throw ShotCameraServerDelegateError.captureFailed("Camera delegate is not attached")
    }

    public func clipStatus(clipId: String) async -> ShotCameraClipStatusResponse? {
        nil
    }

    public func readClipRange(clipId: String, offset: Int64, length: Int) async throws -> ShotCameraClipSlice {
        throw ShotCameraServerDelegateError.notFound(clipId)
    }

    public func deleteClip(clipId: String) async throws -> Bool {
        false
    }
}

// MARK: - UI-Observable Pin & Pending Pair Models

public struct ShotCameraActivePinInfo: Equatable, Hashable, Sendable {
    public let pin: String
    public let expiresAtMs: Int64

    public init(pin: String, expiresAtMs: Int64) {
        self.pin = pin
        self.expiresAtMs = expiresAtMs
    }
}

public struct ShotCameraPendingPairRequest: Equatable, Hashable, Identifiable, Sendable {
    public var id: String { pairSessionId }

    public let pairSessionId: String
    public let clientId: String
    public let clientAppId: String
    public let clientDeviceName: String
    public let confirmationPin: String
    public let createdAtMs: Int64
    public let expiresAtMs: Int64

    public init(
        pairSessionId: String,
        clientId: String,
        clientAppId: String,
        clientDeviceName: String,
        confirmationPin: String,
        createdAtMs: Int64,
        expiresAtMs: Int64
    ) {
        self.pairSessionId = pairSessionId
        self.clientId = clientId
        self.clientAppId = clientAppId
        self.clientDeviceName = clientDeviceName
        self.confirmationPin = confirmationPin
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }
}

public struct ShotCameraHostSnapshot: Equatable, Sendable {
    public let serverId: String
    public let wireIdentity: LanWireIdentity
    public let companionActive: Bool
    public let runtimeState: ShotCameraServerRuntimeState
    public let activePin: ShotCameraActivePinInfo?
    public let pendingPairRequests: [ShotCameraPendingPairRequest]
    public let pairedPeers: [ShotCameraPairedPeerSummary]
    public let spooledClipCount: Int

    public init(
        serverId: String,
        wireIdentity: LanWireIdentity,
        companionActive: Bool,
        runtimeState: ShotCameraServerRuntimeState,
        activePin: ShotCameraActivePinInfo?,
        pendingPairRequests: [ShotCameraPendingPairRequest],
        pairedPeers: [ShotCameraPairedPeerSummary],
        spooledClipCount: Int
    ) {
        self.serverId = serverId
        self.wireIdentity = wireIdentity
        self.companionActive = companionActive
        self.runtimeState = runtimeState
        self.activePin = activePin
        self.pendingPairRequests = pendingPairRequests
        self.pairedPeers = pairedPeers
        self.spooledClipCount = spooledClipCount
    }
}

// MARK: - ShotCameraServerHost Actor

/// Pure Swift 6 actor implementing the `OpenHOYI Shot Camera v1` HTTP server:
/// - `SyncSigner` HMAC-SHA256 authentication + ±300s clock skew + 4096-entry nonce replay guard
/// - Dual `clientId` + `IP` 5-failure pairing brute-force lockout (`PinRateLimiter`)
/// - Strict `409 COMPANION_INACTIVE` camera privacy lock on `/snapshot`, `/start`, `/stop` when `!companionActive`
///   while continuing to allow `/info`, `Range` `GET /v1/camera/clip/{clipId}`, status, and `DELETE`
/// - Bounded 5-clip / 24h pending clip spool eviction
/// - Automatic recording failsafe stop (`maxDurationSeconds`, default `180s`)
public actor ShotCameraServerHost {
    private struct PairSessionRecord: Sendable {
        let request: ShotCameraPendingPairRequest
        var status: String
        var pendingTokenDelivery: String?
        var tokenDelivered: Bool
    }

    private struct ActiveRecording: Sendable {
        let clipId: String
        let shotId: String
        let startedAtMs: Int64
        let deadlineMs: Int64
    }

    private struct SpooledClipEntry: Sendable {
        let clipId: String
        let shotId: String
        let createdAtMs: Int64
    }

    private let secretsStore: ShotCameraSecretsStore
    private var delegate: any ShotCameraServerDelegate
    private let identityProvider: @Sendable () async -> LanWireIdentity
    private let clock: @Sendable () -> Int64
    private let diagnostics: LanDiagnosticRecorder
    private let onStateChanged: (@Sendable () async -> Void)?

    private var nonceCache = NonceCache(
        windowMs: ShotCameraProtocol.nonceWindowMs,
        maxEntries: ShotCameraProtocol.nonceMaxEntries
    )
    private var rateLimiter = PinRateLimiter(
        maxFailures: ShotCameraProtocol.pairMaxFailures,
        lockoutMs: ShotCameraProtocol.pairLockoutMs
    )
    private var pairSessions: [String: PairSessionRecord] = [:]
    private var pairSessionOrder: [String] = []
    private var activePin: String?
    private var activePinExpiresAtMs: Int64 = 0

    private var companionActive: Bool = false
    private var activeRecording: ActiveRecording?
    private var failsafeTask: Task<Void, Never>?
    private var spooledClips: [String: SpooledClipEntry] = [:]
    private var spooledClipOrder: [String] = []

    public init(
        secretsStore: ShotCameraSecretsStore,
        delegate: any ShotCameraServerDelegate = UnavailableShotCameraServerDelegate(),
        identityProvider: @escaping @Sendable () async -> LanWireIdentity,
        clock: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs,
        diagnostics: LanDiagnosticRecorder = LanDiagnosticRecorder(),
        onStateChanged: (@Sendable () async -> Void)? = nil
    ) {
        self.secretsStore = secretsStore
        self.delegate = delegate
        self.identityProvider = identityProvider
        self.clock = clock
        self.diagnostics = diagnostics
        self.onStateChanged = onStateChanged
    }

    /// Replaces the camera capture/spool delegate (e.g. when `HoyiApp` attaches `LocalAVShotCameraSource`).
    public func setDelegate(_ delegate: any ShotCameraServerDelegate) {
        self.delegate = delegate
    }

    public func currentCapabilities() async -> ShotCameraServerCapabilities {
        await delegate.currentCapabilities()
    }

    /// Returns a `Sendable` handler closure ready to pass into `HoyiNWHTTPServer(config:handler:)`.
    public func makeRequestHandler() -> HoyiNWHTTPServer.RequestHandler {
        { [self] request in
            .response(await self.handle(request))
        }
    }

    // MARK: - Companion Privacy Lock & Failsafe Controls

    public func isCompanionActive() -> Bool {
        companionActive
    }

    /// Controls whether live camera endpoints (`/snapshot`, `/start`, `/stop`) are permitted.
    /// Setting `false` immediately stops any in-progress recording into the pending spool so it
    /// remains downloadable via `GET /v1/camera/clip/{clipId}` while blocking new capture requests
    /// with `409 COMPANION_INACTIVE`.
    public func setCompanionActive(_ active: Bool) async {
        let changed = (companionActive != active)
        companionActive = active
        if !active, let running = activeRecording {
            await finalizeActiveRecordingIntoSpool(running)
        }
        if changed {
            await onStateChanged?()
        }
    }

    /// Checks whether the active recording has reached its failsafe deadline (`maxDurationSeconds`)
    /// and stops it into the pending spool if expired. Returns `true` if a failsafe stop fired.
    @discardableResult
    public func enforceRecordingFailsafeIfExpired() async -> Bool {
        guard let running = activeRecording, clock() >= running.deadlineMs else {
            return false
        }
        await finalizeActiveRecordingIntoSpool(running)
        await onStateChanged?()
        return true
    }

    /// Registers an existing clip in the bounded 5-clip / 24h pending spool and prunes overflows/expiries.
    public func registerSpooledClip(clipId: String, shotId: String = "", createdAtMs: Int64? = nil) async {
        let ts = createdAtMs ?? clock()
        if spooledClips[clipId] == nil {
            spooledClipOrder.append(clipId)
        }
        spooledClips[clipId] = SpooledClipEntry(clipId: clipId, shotId: shotId, createdAtMs: ts)
        await pruneExpiredSpooledClips()
    }

    /// Evicts spooled clips older than 24h or exceeding the 5-clip cap via `delegate.deleteClip`.
    @discardableResult
    public func pruneExpiredSpooledClips() async -> [String] {
        let now = clock()
        var evicted: [String] = []
        var surviving: [String] = []
        surviving.reserveCapacity(spooledClipOrder.count)

        for clipId in spooledClipOrder {
            guard let entry = spooledClips[clipId] else { continue }
            if now - entry.createdAtMs > ShotCameraProtocol.spoolTTLMs {
                spooledClips.removeValue(forKey: clipId)
                evicted.append(clipId)
            } else {
                surviving.append(clipId)
            }
        }

        while surviving.count > ShotCameraProtocol.maxSpoolClips {
            let oldest = surviving.removeFirst()
            spooledClips.removeValue(forKey: oldest)
            evicted.append(oldest)
        }

        spooledClipOrder = surviving
        for clipId in evicted {
            _ = try? await delegate.deleteClip(clipId: clipId)
        }
        return evicted
    }

    public func spooledClipIds() -> [String] {
        spooledClipOrder
    }

    /// Clears transient PINs, pending sessions, nonces, lockouts, and failsafe timers (on stop / restore / switch).
    public func resetRuntimeState() async {
        companionActive = false
        failsafeTask?.cancel()
        failsafeTask = nil
        if let running = activeRecording {
            await finalizeActiveRecordingIntoSpool(running)
        }
        activePin = nil
        activePinExpiresAtMs = 0
        pairSessions.removeAll()
        pairSessionOrder.removeAll()
        nonceCache.clear()
        rateLimiter.clearAll()
    }

    // MARK: - Pairing PIN & Interactive Approval Controls

    /// Generates a brand-new 6-digit pairing PIN valid for 60 seconds.
    @discardableResult
    public func generatePin() -> ShotCameraActivePinInfo {
        rotatePin()
    }

    /// Returns the active 6-digit PIN if valid, or generates a fresh one.
    @discardableResult
    public func ensureActivePin() -> ShotCameraActivePinInfo {
        let now = clock()
        if let pin = activePin, now < activePinExpiresAtMs {
            return ShotCameraActivePinInfo(pin: pin, expiresAtMs: activePinExpiresAtMs)
        }
        return rotatePin()
    }

    /// Forces rotation to a fresh 6-digit PIN valid for 60 seconds.
    @discardableResult
    public func rotatePin() -> ShotCameraActivePinInfo {
        let now = clock()
        let fresh = SyncSigner.generatePin()
        activePin = fresh
        activePinExpiresAtMs = now + ShotCameraProtocol.pairPinTTLMs
        return ShotCameraActivePinInfo(pin: fresh, expiresAtMs: activePinExpiresAtMs)
    }

    public func activePinIfValid() -> ShotCameraActivePinInfo? {
        let now = clock()
        guard let pin = activePin, now < activePinExpiresAtMs else { return nil }
        return ShotCameraActivePinInfo(pin: pin, expiresAtMs: activePinExpiresAtMs)
    }

    public func pendingPairRequests() -> [ShotCameraPendingPairRequest] {
        _ = pruneExpiredPairSessions(nowMs: clock())
        return buildPendingList()
    }

    public func approvePendingPair(pairSessionId: String) async throws -> ShotCameraPairedClient? {
        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)
        guard var session = pairSessions[pairSessionId],
              session.status == SyncProtocol.pairStatusPending else {
            return nil
        }

        let token = SyncSigner.generateAuthToken()
        let client = ShotCameraPairedClient(
            clientId: session.request.clientId,
            clientAppId: session.request.clientAppId,
            clientDeviceName: session.request.clientDeviceName,
            authToken: token,
            pairedAtMs: now,
            lastConnectedAtMs: now
        )
        try await secretsStore.savePairedClient(client)

        session.status = SyncProtocol.pairStatusApproved
        session.pendingTokenDelivery = token
        session.tokenDelivered = false
        pairSessions[pairSessionId] = session
        rateLimiter.clear(clientId: session.request.clientId)

        await onStateChanged?()
        return client
    }

    @discardableResult
    public func rejectPendingPair(pairSessionId: String) async -> Bool {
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

    @discardableResult
    public func revokePeer(clientId: String) async throws -> Bool {
        let removed = try await secretsStore.unpairClient(clientId: clientId)
        if removed {
            rateLimiter.clear(clientId: clientId)
            await onStateChanged?()
        }
        return removed
    }

    public func pairedPeers() async -> [ShotCameraPairedPeerSummary] {
        await secretsStore.pairedClientSummaries()
    }

    public func pairingQRURI(host: String, port: UInt16, ensurePin: Bool = false) async -> String {
        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        let pin = ensurePin ? ensureActivePin().pin : (activePinIfValid()?.pin ?? "")
        let payload = ShotCameraPairingQRPayload(
            version: ShotCameraProtocol.protocolVersion,
            serverId: serverId,
            host: host,
            port: port,
            pin: pin,
            wireIdentity: identity
        )
        return ShotCameraPairingQRCodec.encode(payload)
    }

    public func snapshot() async -> ShotCameraHostSnapshot {
        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        let pending = pendingPairRequests()
        let peers = await pairedPeers()
        let runtimeState: ShotCameraServerRuntimeState = activeRecording != nil ? .recording : .idle
        return ShotCameraHostSnapshot(
            serverId: serverId,
            wireIdentity: identity,
            companionActive: companionActive,
            runtimeState: runtimeState,
            activePin: activePinIfValid(),
            pendingPairRequests: pending,
            pairedPeers: peers,
            spooledClipCount: spooledClips.count
        )
    }

    // MARK: - HTTP Router

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        do {
            if request.method == "GET" && request.path == ShotCameraProtocol.pathInfo {
                return try await handleInfo(request)
            }
            if request.method == "GET" && request.path == ShotCameraProtocol.pathTime {
                return try handleTime()
            }
            if request.method == "POST" && request.path == ShotCameraProtocol.pathPairComplete {
                return try await handlePairComplete(request)
            }
            if request.method == "POST" && request.path == ShotCameraProtocol.pathPairRequest {
                return try await handlePairRequest(request)
            }
            if request.method == "GET"
                && (request.path == ShotCameraProtocol.pathPairStatus || request.path.hasPrefix(ShotCameraProtocol.pathPairStatusPrefix)) {
                return try await handlePairStatus(request)
            }
            if request.method == "GET" && request.path == ShotCameraProtocol.pathSnapshot {
                return try await handleSnapshot(request)
            }
            if request.method == "POST" && request.path == ShotCameraProtocol.pathStart {
                return try await handleStart(request)
            }
            if request.method == "POST" && request.path == ShotCameraProtocol.pathStop {
                return try await handleStop(request)
            }
            if request.path.hasPrefix(ShotCameraProtocol.pathClipPrefix) {
                return try await handleClipRoute(request)
            }
            return errorResponse(statusCode: 404, code: ShotCameraProtocol.errNotFound, message: "Unknown endpoint: \(request.path)")
        } catch is DecodingError {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid JSON payload")
        } catch let delegateError as ShotCameraServerDelegateError {
            return mapDelegateError(delegateError)
        } catch {
            return errorResponse(statusCode: 500, code: ShotCameraProtocol.errInternal, message: "Internal camera server error")
        }
    }

    // MARK: - Public & Pairing Endpoints

    private func handleInfo(_ request: HTTPRequest) async throws -> HTTPResponse {
        let identity = await identityProvider()
        let serverId = await secretsStore.serverId()
        let capabilities = await delegate.currentCapabilities()
        let clientId = request.header(ShotCameraProtocol.headerClientId) ?? ""
        let paired: Bool
        if !clientId.isEmpty, let token = await secretsStore.clientAuthToken(for: clientId), !token.isEmpty {
            paired = true
        } else {
            paired = false
        }

        let state: ShotCameraServerRuntimeState = activeRecording != nil ? .recording : .idle
        let payload = ShotCameraInfoResponse(
            protocolVersion: ShotCameraProtocol.protocolVersion,
            serverId: serverId,
            serverAppId: identity.serverAppId,
            serverBuildType: identity.serverBuildType,
            deviceName: identity.displayName,
            kind: capabilities.kind,
            mode: capabilities.mode,
            companionActive: companionActive,
            state: state,
            lenses: capabilities.lenses,
            supportsTorch: capabilities.supportsTorch,
            batteryPercent: paired ? capabilities.batteryPercent : nil,
            serverTimeMs: clock(),
            requiresPairing: capabilities.kind == .iphoneCompanion,
            pairedWithClient: paired
        )
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(payload))
    }

    private func handleTime() throws -> HTTPResponse {
        let receivedAt = clock()
        let repliedAt = max(receivedAt, clock())
        let payload = ShotCameraTimeResponse(
            serverReceivedAtMs: receivedAt,
            serverRepliedAtMs: repliedAt
        )
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(payload))
    }

    private func handlePairComplete(_ request: HTTPRequest) async throws -> HTTPResponse {
        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body
        let req = try ShotCameraDTOCodec.decode(ShotCameraPairCompleteRequest.self, from: bodyData)
        let clientId = req.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, clientId.count <= 128 else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid clientId")
        }

        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)

        let retrySec = rateLimiter.lockedRetryAfterSeconds(
            clientId: clientId,
            remoteAddress: request.remoteAddress,
            nowMs: now
        )
        if retrySec > 0 {
            diagnostics.record(.shotCameraPairLocked, service: .shotCamera, httpStatus: 429, code: ShotCameraProtocol.errRateLimited)
            let resp = ShotCameraPairPollResponse(
                status: SyncProtocol.pairStatusRateLimited,
                message: "Too many failed pairing attempts",
                retryAfterSeconds: retrySec
            )
            return .json(
                statusCode: 429,
                data: try ShotCameraDTOCodec.encode(resp),
                extraHeaders: ["Retry-After": String(retrySec)]
            )
        }

        let providedPin = req.pin.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = !providedPin.isEmpty
            && activePin != nil
            && now < activePinExpiresAtMs
            && SyncSigner.constantTimeEquals(activePin ?? "", providedPin)

        guard valid else {
            let outcome = rateLimiter.recordFailure(
                clientId: clientId,
                remoteAddress: request.remoteAddress,
                nowMs: now
            )
            if outcome.locked {
                diagnostics.record(.shotCameraPairLocked, service: .shotCamera, httpStatus: 429, code: ShotCameraProtocol.errRateLimited)
                let resp = ShotCameraPairPollResponse(
                    status: SyncProtocol.pairStatusRateLimited,
                    message: "Locked",
                    retryAfterSeconds: outcome.retryAfterSeconds
                )
                return .json(
                    statusCode: 429,
                    data: try ShotCameraDTOCodec.encode(resp),
                    extraHeaders: ["Retry-After": String(outcome.retryAfterSeconds)]
                )
            } else {
                diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 403, code: SyncProtocol.pairStatusRejected)
                let resp = ShotCameraPairPollResponse(
                    status: SyncProtocol.pairStatusRejected,
                    message: "Invalid or expired PIN"
                )
                return .json(statusCode: 403, data: try ShotCameraDTOCodec.encode(resp))
            }
        }

        let token = SyncSigner.generateAuthToken()
        activePin = nil
        activePinExpiresAtMs = 0
        rateLimiter.clear(clientId: clientId, remoteAddress: request.remoteAddress)

        let client = ShotCameraPairedClient(
            clientId: clientId,
            clientAppId: req.clientAppId,
            clientDeviceName: req.clientDeviceName,
            authToken: token,
            pairedAtMs: now,
            lastConnectedAtMs: now
        )
        try await secretsStore.savePairedClient(client)
        await onStateChanged?()

        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        let resp = ShotCameraPairPollResponse(
            pairSessionId: "cps-\(UUID().uuidString.lowercased())",
            status: SyncProtocol.pairStatusApproved,
            expiresInSeconds: 0,
            authToken: token,
            serverId: serverId,
            deviceName: identity.displayName
        )
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(resp))
    }

    private func handlePairRequest(_ request: HTTPRequest) async throws -> HTTPResponse {
        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body
        let req = try ShotCameraDTOCodec.decode(ShotCameraPairRequest.self, from: bodyData)
        let clientId = req.clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientId.isEmpty, clientId.count <= 128 else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid clientId")
        }

        let now = clock()
        _ = pruneExpiredPairSessions(nowMs: now)

        let retrySec = rateLimiter.lockedRetryAfterSeconds(
            clientId: clientId,
            remoteAddress: request.remoteAddress,
            nowMs: now
        )
        if retrySec > 0 {
            diagnostics.record(.shotCameraPairLocked, service: .shotCamera, httpStatus: 429, code: ShotCameraProtocol.errRateLimited)
            let resp = ShotCameraPairPollResponse(
                status: SyncProtocol.pairStatusRateLimited,
                message: "Too many failed pairing attempts",
                retryAfterSeconds: retrySec
            )
            return .json(
                statusCode: 429,
                data: try ShotCameraDTOCodec.encode(resp),
                extraHeaders: ["Retry-After": String(retrySec)]
            )
        }

        let pinInfo = ensureActivePin()
        let sid = "cps-\(UUID().uuidString.lowercased())"
        let expiresAt = now + ShotCameraProtocol.pairPinTTLMs
        let pending = ShotCameraPendingPairRequest(
            pairSessionId: sid,
            clientId: clientId,
            clientAppId: req.clientAppId,
            clientDeviceName: req.clientDeviceName,
            confirmationPin: pinInfo.pin,
            createdAtMs: now,
            expiresAtMs: expiresAt
        )
        pairSessions[sid] = PairSessionRecord(
            request: pending,
            status: SyncProtocol.pairStatusPending,
            pendingTokenDelivery: nil,
            tokenDelivered: false
        )
        pairSessionOrder.append(sid)
        await onStateChanged?()

        let resp = ShotCameraPairPollResponse(
            pairSessionId: sid,
            status: SyncProtocol.pairStatusPending,
            expiresInSeconds: Int(max(1, (expiresAt - now) / 1_000))
        )
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(resp))
    }

    private func handlePairStatus(_ request: HTTPRequest) async throws -> HTTPResponse {
        let pairSessionId: String
        if request.path.hasPrefix(ShotCameraProtocol.pathPairStatusPrefix) {
            pairSessionId = String(request.path.dropFirst(ShotCameraProtocol.pathPairStatusPrefix.count))
        } else {
            pairSessionId = request.queryValue("pairSessionId") ?? ""
        }
        let clientId = request.queryValue("clientId")
            ?? request.header(ShotCameraProtocol.headerClientId)
            ?? ""

        guard ShotCameraProtocol.isValidPairSessionId(pairSessionId), !clientId.isEmpty else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "pairSessionId and clientId required")
        }

        let now = clock()
        let expiredAny = pruneExpiredPairSessions(nowMs: now)

        let serverId = await secretsStore.serverId()
        let identity = await identityProvider()
        var resp = ShotCameraPairPollResponse(
            pairSessionId: pairSessionId,
            status: SyncProtocol.pairStatusExpired,
            expiresInSeconds: 0,
            authToken: nil,
            serverId: serverId,
            deviceName: identity.displayName
        )

        if var session = pairSessions[pairSessionId], session.request.clientId == clientId {
            if session.status == SyncProtocol.pairStatusPending {
                resp = ShotCameraPairPollResponse(
                    pairSessionId: pairSessionId,
                    status: session.status,
                    expiresInSeconds: Int(max(0, (session.request.expiresAtMs - now) / 1_000)),
                    authToken: nil,
                    serverId: serverId,
                    deviceName: identity.displayName
                )
            } else if session.status == SyncProtocol.pairStatusApproved {
                let deliveredToken: String?
                if !session.tokenDelivered {
                    deliveredToken = session.pendingTokenDelivery
                    session.pendingTokenDelivery = nil
                    session.tokenDelivered = true
                    pairSessions[pairSessionId] = session
                } else {
                    deliveredToken = nil
                }
                resp = ShotCameraPairPollResponse(
                    pairSessionId: pairSessionId,
                    status: session.status,
                    expiresInSeconds: 0,
                    authToken: deliveredToken,
                    serverId: serverId,
                    deviceName: identity.displayName
                )
            } else {
                resp = ShotCameraPairPollResponse(
                    pairSessionId: pairSessionId,
                    status: session.status,
                    expiresInSeconds: 0,
                    authToken: nil,
                    serverId: serverId,
                    deviceName: identity.displayName
                )
            }
        }

        if expiredAny {
            await onStateChanged?()
        }
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(resp))
    }

    // MARK: - Authenticated Camera Capture Endpoints (Require companionActive == true)

    private func handleSnapshot(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated:
            break
        case .rejected(let errResp):
            return errResp
        }

        guard companionActive else {
            diagnostics.record(.shotCameraInactiveRejected, service: .shotCamera, httpStatus: 409, code: ShotCameraProtocol.errCompanionInactive)
            return errorResponse(
                statusCode: 409,
                code: ShotCameraProtocol.errCompanionInactive,
                message: "Companion camera screen is not active"
            )
        }

        let options = parseSnapshotOptions(from: request)
        let jpeg = try await delegate.captureSnapshot(options: options)
        guard jpeg.count <= ShotCameraProtocol.maxSnapshotBytes else {
            return errorResponse(
                statusCode: 413,
                code: ShotCameraProtocol.errPayloadTooLarge,
                message: "Snapshot exceeds 1 MiB limit"
            )
        }
        return HTTPResponse(
            statusCode: 200,
            contentType: "image/jpeg",
            body: jpeg,
            extraHeaders: [
                ShotCameraProtocol.headerServerTimeMs: String(clock()),
            ]
        )
    }

    private func handleStart(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated:
            break
        case .rejected(let errResp):
            return errResp
        }

        guard companionActive else {
            diagnostics.record(.shotCameraInactiveRejected, service: .shotCamera, httpStatus: 409, code: ShotCameraProtocol.errCompanionInactive)
            return errorResponse(
                statusCode: 409,
                code: ShotCameraProtocol.errCompanionInactive,
                message: "Companion camera screen is not active"
            )
        }

        _ = await enforceRecordingFailsafeIfExpired()
        guard activeRecording == nil else {
            return errorResponse(
                statusCode: 409,
                code: ShotCameraProtocol.errBusyRecording,
                message: "Camera is already recording a clip"
            )
        }

        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body
        let rawReq = try ShotCameraDTOCodec.decode(ShotCameraStartRequest.self, from: bodyData)
        let shotId = rawReq.shotId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !shotId.isEmpty else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "shotId must be non-empty")
        }

        let clampedDuration = Self.clampMaxDurationSeconds(rawReq.maxDurationSeconds)
        let normalizedReq = ShotCameraStartRequest(
            shotId: shotId,
            shotStartedAtMs: rawReq.shotStartedAtMs,
            maxDurationSeconds: clampedDuration,
            resolution: rawReq.resolution,
            fps: max(1, min(60, rawReq.fps)),
            lens: rawReq.lens,
            torch: rawReq.torch
        )

        let receivedAt = clock()
        let delegateResp = try await delegate.startLocalClip(request: normalizedReq)
        let resolvedClipId = delegateResp.clipId
        let resolvedShotId = delegateResp.shotId.isEmpty ? shotId : delegateResp.shotId

        let running = ActiveRecording(
            clipId: resolvedClipId,
            shotId: resolvedShotId,
            startedAtMs: receivedAt,
            deadlineMs: max(receivedAt, clock()) + Int64(clampedDuration) * 1_000
        )
        activeRecording = running
        armFailsafeTimer(clipId: running.clipId, durationSeconds: clampedDuration)
        await onStateChanged?()

        // Stamp `serverRepliedAtMs` at the actual response-emission boundary (after state hooks)
        // so single-request RTT midpoint calibration sees symmetric receive/send timestamps.
        let repliedAt = max(receivedAt, clock())
        let effectiveReceivedAt = delegateResp.serverReceivedAtMs > 0
            ? min(receivedAt, delegateResp.serverReceivedAtMs)
            : receivedAt
        let effectiveRepliedAt = max(repliedAt, delegateResp.serverRepliedAtMs)

        let finalResp = ShotCameraStartResponse(
            clipId: resolvedClipId,
            shotId: resolvedShotId,
            serverReceivedAtMs: effectiveReceivedAt,
            recordingFirstFrameAtMs: delegateResp.recordingFirstFrameAtMs,
            serverRepliedAtMs: effectiveRepliedAt
        )

        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(finalResp))
    }

    private func handleStop(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated:
            break
        case .rejected(let errResp):
            return errResp
        }

        guard companionActive else {
            diagnostics.record(.shotCameraInactiveRejected, service: .shotCamera, httpStatus: 409, code: ShotCameraProtocol.errCompanionInactive)
            return errorResponse(
                statusCode: 409,
                code: ShotCameraProtocol.errCompanionInactive,
                message: "Companion camera screen is not active"
            )
        }

        let bodyData = request.body.isEmpty ? Data("{}".utf8) : request.body
        let stopReq = try ShotCameraDTOCodec.decode(ShotCameraStopRequest.self, from: bodyData)
        guard ShotCameraProtocol.isValidClipId(stopReq.clipId) else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid clipId")
        }

        if activeRecording?.clipId == stopReq.clipId {
            activeRecording = nil
            failsafeTask?.cancel()
            failsafeTask = nil
        }

        let stopResp = try await delegate.stopLocalClip(request: stopReq)
        await registerSpooledClip(clipId: stopResp.clipId, shotId: stopReq.shotId, createdAtMs: clock())
        await onStateChanged?()

        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(stopResp))
    }

    // MARK: - Authenticated Clip Transfer & Deletion Endpoints (Allowed Even When !companionActive)

    private func handleClipRoute(_ request: HTTPRequest) async throws -> HTTPResponse {
        switch await authenticateAndConsumeNonce(request) {
        case .authenticated:
            break
        case .rejected(let errResp):
            return errResp
        }

        let suffix = String(request.path.dropFirst(ShotCameraProtocol.pathClipPrefix.count))
        if request.method == "GET" && suffix.hasSuffix("/status") {
            let clipId = String(suffix.dropLast("/status".count))
            guard ShotCameraProtocol.isValidClipId(clipId) else {
                return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid clipId")
            }
            _ = await pruneExpiredSpooledClips()
            guard let status = await delegate.clipStatus(clipId: clipId) else {
                return errorResponse(statusCode: 404, code: ShotCameraProtocol.errNotFound, message: "Clip not found")
            }
            return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(status))
        }

        guard ShotCameraProtocol.isValidClipId(suffix) else {
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: "Invalid clipId")
        }
        let clipId = suffix

        if request.method == "GET" {
            return try await handleClipDownload(request: request, clipId: clipId)
        }
        if request.method == "DELETE" {
            return try await handleClipDelete(clipId: clipId)
        }
        return errorResponse(statusCode: 405, code: ShotCameraProtocol.errBadRequest, message: "Method not allowed")
    }

    private func handleClipDownload(request: HTTPRequest, clipId: String) async throws -> HTTPResponse {
        _ = await pruneExpiredSpooledClips()

        let rawRange = request.header("Range")?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedRange: (start: Int64, end: Int64?)?
        if let rawRange, !rawRange.isEmpty {
            guard let range = Self.parseByteRangeHeader(rawRange) else {
                return errorResponse(
                    statusCode: 416,
                    code: ShotCameraProtocol.errRangeNotSatisfiable,
                    message: "Invalid Range header"
                )
            }
            parsedRange = range
        } else {
            parsedRange = nil
        }

        let offset = parsedRange?.start ?? 0
        let requestedLength: Int
        if let range = parsedRange, let end = range.end {
            let span = end - range.start + 1
            requestedLength = Int(min(Int64(ShotCameraProtocol.maxServerRangeSliceBytes), max(1, span)))
        } else {
            requestedLength = ShotCameraProtocol.maxServerRangeSliceBytes
        }

        let slice = try await delegate.readClipRange(clipId: clipId, offset: offset, length: requestedLength)
        guard slice.totalBytes >= 0 else {
            return errorResponse(statusCode: 404, code: ShotCameraProtocol.errNotFound, message: "Clip unavailable")
        }

        if slice.totalBytes == 0 {
            if parsedRange != nil {
                return errorResponse(
                    statusCode: 416,
                    code: ShotCameraProtocol.errRangeNotSatisfiable,
                    message: "Empty clip cannot satisfy Range",
                    extraHeaders: ["Content-Range": "bytes */0"]
                )
            }
            return HTTPResponse(
                statusCode: 200,
                contentType: slice.contentType,
                body: Data(),
                extraHeaders: [
                    "Accept-Ranges": "bytes",
                    ShotCameraProtocol.headerFileSha256: slice.sha256,
                ]
            )
        }

        guard offset >= 0 && offset < slice.totalBytes else {
            return errorResponse(
                statusCode: 416,
                code: ShotCameraProtocol.errRangeNotSatisfiable,
                message: "Requested range start out of bounds",
                extraHeaders: ["Content-Range": "bytes */\(slice.totalBytes)"]
            )
        }

        let boundedData: Data
        if slice.data.count > ShotCameraProtocol.maxServerRangeSliceBytes {
            boundedData = Data(slice.data.prefix(ShotCameraProtocol.maxServerRangeSliceBytes))
        } else {
            boundedData = slice.data
        }
        guard !boundedData.isEmpty else {
            return errorResponse(
                statusCode: 416,
                code: ShotCameraProtocol.errRangeNotSatisfiable,
                message: "Empty slice for requested range",
                extraHeaders: ["Content-Range": "bytes */\(slice.totalBytes)"]
            )
        }

        let actualEnd = offset + Int64(boundedData.count) - 1
        let isPartial = (parsedRange != nil) || (Int64(boundedData.count) < slice.totalBytes)
        if isPartial {
            return HTTPResponse(
                statusCode: 206,
                contentType: slice.contentType,
                body: boundedData,
                extraHeaders: [
                    "Accept-Ranges": "bytes",
                    "Content-Range": "bytes \(offset)-\(actualEnd)/\(slice.totalBytes)",
                    ShotCameraProtocol.headerFileSha256: slice.sha256,
                ]
            )
        } else {
            return HTTPResponse(
                statusCode: 200,
                contentType: slice.contentType,
                body: boundedData,
                extraHeaders: [
                    "Accept-Ranges": "bytes",
                    ShotCameraProtocol.headerFileSha256: slice.sha256,
                ]
            )
        }
    }

    private func handleClipDelete(clipId: String) async throws -> HTTPResponse {
        spooledClips.removeValue(forKey: clipId)
        spooledClipOrder.removeAll(where: { $0 == clipId })
        let deleted = try await delegate.deleteClip(clipId: clipId)
        guard deleted else {
            return errorResponse(statusCode: 404, code: ShotCameraProtocol.errNotFound, message: "Clip not found")
        }
        await onStateChanged?()
        let resp = ShotCameraDeleteClipResponse(clipId: clipId, deleted: true)
        return .json(statusCode: 200, data: try ShotCameraDTOCodec.encode(resp))
    }

    // MARK: - HMAC Auth + Clock Skew + Nonce Replay Guard

    private enum AuthResult {
        case authenticated(String)
        case rejected(HTTPResponse)
    }

    private func authenticateAndConsumeNonce(_ request: HTTPRequest) async -> AuthResult {
        guard let clientId = request.header(ShotCameraProtocol.headerClientId), !clientId.isEmpty,
              let tsRaw = request.header(ShotCameraProtocol.headerTimestampMs),
              let nonce = request.header(ShotCameraProtocol.headerNonce),
              let signature = request.header(ShotCameraProtocol.headerSignature) else {
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errUnauthorized, reason: "missing_headers")
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errUnauthorized, message: "Missing authentication headers"))
        }

        guard let timestampMs = Int64(tsRaw.trimmingCharacters(in: .whitespaces)) else {
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errUnauthorized, reason: "bad_timestamp")
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errUnauthorized, message: "Invalid timestamp header"))
        }

        let now = clock()
        guard SyncSigner.isTimestampWithinWindow(
            requestTimestampMs: timestampMs,
            nowMs: now,
            maxSkewMs: ShotCameraProtocol.clockSkewMaxMs
        ) else {
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errClockSkew)
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errClockSkew, message: "Clock skew exceeds 5 minutes"))
        }

        guard let authToken = await secretsStore.clientAuthToken(for: clientId), !authToken.isEmpty else {
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errUnauthorized, reason: "unpaired")
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errUnauthorized, message: "Client is not paired"))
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
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errUnauthorized, reason: "bad_hmac")
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errUnauthorized, message: "Invalid HMAC signature"))
        }

        guard nonceCache.checkAndRecord(clientId: clientId, nonce: nonce, nowMs: now) else {
            diagnostics.record(.shotCameraAuthFailed, service: .shotCamera, httpStatus: 401, code: ShotCameraProtocol.errReplayNonce)
            return .rejected(errorResponse(statusCode: 401, code: ShotCameraProtocol.errReplayNonce, message: "Replayed or invalid nonce"))
        }

        try? await secretsStore.touchClientLastConnected(clientId: clientId, nowMs: now)
        return .authenticated(clientId)
    }

    // MARK: - Internal Helpers

    private func armFailsafeTimer(clipId: String, durationSeconds: Int) {
        failsafeTask?.cancel()
        failsafeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(durationSeconds))
            guard !Task.isCancelled else { return }
            await self?.handleFailsafeTimerFired(clipId: clipId)
        }
    }

    private func handleFailsafeTimerFired(clipId: String) async {
        guard let running = activeRecording, running.clipId == clipId else { return }
        await finalizeActiveRecordingIntoSpool(running)
        await onStateChanged?()
    }

    private func finalizeActiveRecordingIntoSpool(_ running: ActiveRecording) async {
        if activeRecording?.clipId == running.clipId {
            activeRecording = nil
        }
        failsafeTask?.cancel()
        failsafeTask = nil
        let stopReq = ShotCameraStopRequest(clipId: running.clipId, shotId: running.shotId, tailMs: 0)
        if let stopResp = try? await delegate.stopLocalClip(request: stopReq) {
            await registerSpooledClip(clipId: stopResp.clipId, shotId: running.shotId, createdAtMs: clock())
        }
    }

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
            if nowMs - session.request.createdAtMs > ShotCameraProtocol.pairLockoutMs {
                pairSessions.removeValue(forKey: sid)
            } else {
                remainingOrder.append(sid)
            }
        }
        pairSessionOrder = remainingOrder
        return expiredAny
    }

    private func buildPendingList() -> [ShotCameraPendingPairRequest] {
        pairSessionOrder.compactMap { sid in
            guard let session = pairSessions[sid],
                  session.status == SyncProtocol.pairStatusPending else {
                return nil
            }
            return session.request
        }
    }

    private func parseSnapshotOptions(from request: HTTPRequest) -> ShotCameraSnapshotOptions {
        let lens = request.queryValue("lens")
        let torch = request.queryValue("torch").flatMap(ShotCameraTorchLevel.init(rawValue:))
        let focusX = request.queryValue("focusX").flatMap(Double.init).map { min(1.0, max(0.0, $0)) }
        let focusY = request.queryValue("focusY").flatMap(Double.init).map { min(1.0, max(0.0, $0)) }
        let maxWidth = request.queryValue("maxWidth").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
        return ShotCameraSnapshotOptions(
            lens: lens,
            torch: torch,
            focusX: focusX,
            focusY: focusY,
            maxWidth: maxWidth
        )
    }

    private func mapDelegateError(_ error: ShotCameraServerDelegateError) -> HTTPResponse {
        switch error {
        case .busyRecording(let msg):
            return errorResponse(statusCode: 409, code: ShotCameraProtocol.errBusyRecording, message: msg)
        case .notFound(let msg):
            return errorResponse(statusCode: 404, code: ShotCameraProtocol.errNotFound, message: msg)
        case .rangeNotSatisfiable(let totalBytes):
            return errorResponse(
                statusCode: 416,
                code: ShotCameraProtocol.errRangeNotSatisfiable,
                message: "Range not satisfiable",
                extraHeaders: ["Content-Range": "bytes */\(max(0, totalBytes))"]
            )
        case .badRequest(let msg):
            return errorResponse(statusCode: 400, code: ShotCameraProtocol.errBadRequest, message: msg)
        case .captureFailed(let msg):
            return errorResponse(statusCode: 503, code: ShotCameraProtocol.errServiceUnavailable, message: msg)
        }
    }

    private func errorResponse(
        statusCode: Int,
        code: String,
        message: String,
        retryAfterSeconds: Int = 0,
        extraHeaders: [String: String] = [:]
    ) -> HTTPResponse {
        let payload = ShotCameraErrorResponse(
            error: code,
            message: message,
            serverTimeMs: clock(),
            retryAfterSeconds: retryAfterSeconds
        )
        var headers = extraHeaders
        if retryAfterSeconds > 0 {
            headers["Retry-After"] = String(retryAfterSeconds)
        }
        if let data = try? ShotCameraDTOCodec.encode(payload) {
            return .json(statusCode: statusCode, data: data, extraHeaders: headers)
        }
        return .json(statusCode: statusCode, string: "{\"error\":\"\(code)\"}", extraHeaders: headers)
    }

    private static func clampMaxDurationSeconds(_ raw: Int) -> Int {
        if raw <= 0 {
            return ShotCameraProtocol.defaultMaxDurationSeconds
        }
        return min(
            ShotCameraProtocol.maxAllowedDurationSeconds,
            max(ShotCameraProtocol.minMaxDurationSeconds, raw)
        )
    }

    /// Parses single-range `Range: bytes=start-end` or `Range: bytes=start-`.
    public nonisolated static func parseByteRangeHeader(_ header: String) -> (start: Int64, end: Int64?)? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst("bytes=".count)).trimmingCharacters(in: .whitespaces)
        // Reject multi-range specs and empty specs.
        guard !spec.isEmpty, !spec.contains(",") else { return nil }
        guard let dash = spec.firstIndex(of: "-") else { return nil }
        let startStr = String(spec[..<dash]).trimmingCharacters(in: .whitespaces)
        let endStr = String(spec[spec.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
        // Reject suffix ranges (`bytes=-500`) since clips are downloaded sequentially from known offsets.
        guard !startStr.isEmpty, let start = Int64(startStr), start >= 0 else { return nil }
        if endStr.isEmpty {
            return (start: start, end: nil)
        }
        guard let end = Int64(endStr), end >= start else { return nil }
        return (start: start, end: end)
    }
}
