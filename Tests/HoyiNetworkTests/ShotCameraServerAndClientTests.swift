import CryptoKit
import Foundation
import HoyiData
import Testing
@testable import HoyiNetwork

// MARK: - Test Clock & Fake Camera Server Delegate

private final class ShotCamTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ startMs: Int64 = 1_750_000_000_000) {
        self.current = startMs
    }

    func now() -> Int64 {
        lock.withLock { current }
    }

    func advance(by deltaMs: Int64) {
        lock.withLock { current += deltaMs }
    }
}

private actor FakeShotCameraDelegate: ShotCameraServerDelegate {
    struct StoredClip: Sendable {
        let clipId: String
        let shotId: String
        let data: Data
        let sha256: String
        var status: ShotCameraClipStatus
        var statusPollsBeforeReady: Int
    }

    var capabilities: ShotCameraServerCapabilities
    var snapshotData: Data
    var clips: [String: StoredClip] = [:]
    var deletedClipIds: [String] = []
    var startedRequests: [ShotCameraStartRequest] = []
    var stoppedRequests: [ShotCameraStopRequest] = []
    var snapshotRequests: [ShotCameraSnapshotOptions] = []
    var nextClipId: String = "clip_test_1"
    var nextFirstFrameOffsetMs: Int64? = 45
    var stopReturnsFinalizingPolls: Int = 0
    var corruptHeaderSha256Override: String?
    private let clock: ShotCamTestClock

    init(
        clock: ShotCamTestClock,
        capabilities: ShotCameraServerCapabilities = ShotCameraServerCapabilities(
            kind: .iphoneCompanion,
            mode: .clip,
            lenses: ["0.5x", "1x", "2x"],
            supportsTorch: true,
            batteryPercent: 86
        ),
        snapshotData: Data = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
    ) {
        self.clock = clock
        self.capabilities = capabilities
        self.snapshotData = snapshotData
    }

    func storeClip(
        clipId: String,
        shotId: String = "shot_1",
        data: Data,
        status: ShotCameraClipStatus = .ready,
        statusPollsBeforeReady: Int = 0
    ) {
        let sha = SyncSigner.sha256Hex(data)
        clips[clipId] = StoredClip(
            clipId: clipId,
            shotId: shotId,
            data: data,
            sha256: sha,
            status: status,
            statusPollsBeforeReady: statusPollsBeforeReady
        )
    }

    func setNextClipId(_ clipId: String) {
        nextClipId = clipId
    }

    func setStopReturnsFinalizingPolls(_ polls: Int) {
        stopReturnsFinalizingPolls = polls
    }

    func setCorruptHeaderSha256Override(_ sha: String?) {
        corruptHeaderSha256Override = sha
    }

    func currentCapabilities() async -> ShotCameraServerCapabilities {
        capabilities
    }

    func captureSnapshot(options: ShotCameraSnapshotOptions) async throws -> Data {
        snapshotRequests.append(options)
        return snapshotData
    }

    func startLocalClip(request: ShotCameraStartRequest) async throws -> ShotCameraStartResponse {
        startedRequests.append(request)
        let now = clock.now()
        let firstFrame = nextFirstFrameOffsetMs.map { now + $0 }
        return ShotCameraStartResponse(
            clipId: nextClipId,
            shotId: request.shotId,
            serverReceivedAtMs: now,
            recordingFirstFrameAtMs: firstFrame,
            serverRepliedAtMs: now
        )
    }

    func stopLocalClip(request: ShotCameraStopRequest) async throws -> ShotCameraStopResponse {
        stoppedRequests.append(request)
        let clipId = request.clipId
        if clips[clipId] == nil {
            let synthetic = Data(repeating: 0x5A, count: 64_000)
            storeClip(
                clipId: clipId,
                shotId: request.shotId,
                data: synthetic,
                status: stopReturnsFinalizingPolls > 0 ? .finalizing : .ready,
                statusPollsBeforeReady: stopReturnsFinalizingPolls
            )
        }
        guard let stored = clips[clipId] else {
            throw ShotCameraServerDelegateError.notFound(clipId)
        }
        return ShotCameraStopResponse(
            clipId: clipId,
            status: stored.status,
            durationMs: 28_500,
            sizeBytes: Int64(stored.data.count),
            sha256: stored.status == .ready ? stored.sha256 : "",
            width: 1280,
            height: 720,
            fps: 30.0,
            codec: "hevc"
        )
    }

    func clipStatus(clipId: String) async -> ShotCameraClipStatusResponse? {
        guard var stored = clips[clipId] else { return nil }
        if stored.status == .finalizing {
            if stored.statusPollsBeforeReady > 0 {
                stored.statusPollsBeforeReady -= 1
                if stored.statusPollsBeforeReady == 0 {
                    stored.status = .ready
                }
                clips[clipId] = stored
            } else {
                stored.status = .ready
                clips[clipId] = stored
            }
        }
        return ShotCameraClipStatusResponse(
            clipId: stored.clipId,
            shotId: stored.shotId,
            status: stored.status,
            durationMs: 28_500,
            sizeBytes: Int64(stored.data.count),
            sha256: stored.status == .ready ? stored.sha256 : "",
            width: 1280,
            height: 720,
            fps: 30.0,
            codec: "hevc"
        )
    }

    func readClipRange(clipId: String, offset: Int64, length: Int) async throws -> ShotCameraClipSlice {
        guard let stored = clips[clipId] else {
            throw ShotCameraServerDelegateError.notFound(clipId)
        }
        let total = Int64(stored.data.count)
        guard offset >= 0, offset < total else {
            throw ShotCameraServerDelegateError.rangeNotSatisfiable(totalBytes: total)
        }
        let startIdx = Int(offset)
        let endIdx = min(stored.data.count, startIdx + max(1, length))
        let sliceData = Data(stored.data[startIdx..<endIdx])
        return ShotCameraClipSlice(
            data: sliceData,
            totalBytes: total,
            sha256: corruptHeaderSha256Override ?? stored.sha256,
            contentType: "video/mp4"
        )
    }

    func deleteClip(clipId: String) async throws -> Bool {
        deletedClipIds.append(clipId)
        return clips.removeValue(forKey: clipId) != nil
    }
}

private actor HeaderCaptureBox {
    var capturedAuthorizationHeaders: [String?] = []
    var capturedPaths: [String] = []

    func record(path: String, authorization: String?) {
        capturedPaths.append(path)
        capturedAuthorizationHeaders.append(authorization)
    }
}

// MARK: - Helper to Build Signed Raw Requests

private func makeSignedRawHeaders(
    clientId: String,
    authToken: String,
    method: String,
    path: String,
    timestampMs: Int64,
    nonce: String = SyncSigner.generateNonceHex(),
    body: Data = Data(),
    extra: [String: String] = [:]
) -> [String: String] {
    let sig = SyncSigner.signRequest(
        authToken: authToken,
        method: method,
        path: path,
        timestampMs: timestampMs,
        nonce: nonce,
        body: body
    )
    var headers = extra
    headers[ShotCameraProtocol.headerCameraProtocol] = String(ShotCameraProtocol.protocolVersion)
    headers[ShotCameraProtocol.headerClientId] = clientId
    headers[ShotCameraProtocol.headerTimestampMs] = String(timestampMs)
    headers[ShotCameraProtocol.headerNonce] = nonce
    headers[ShotCameraProtocol.headerSignature] = sig
    return headers
}

// MARK: - Test Suite

@Suite("ShotCameraServerHost & ShotCameraClient")
struct ShotCameraServerAndClientTests {

    @Test("RTT midpoint calibration yields calibrated for <=250ms and uncalibrated for >250ms or nil firstFrame")
    func testRttCalibrationMath() {
        // Server clock is +5000ms ahead of controller; RTT = 40ms; first frame at server 15100ms (= controller 10100ms)
        let ok = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_020, t2: 15_020, t3: 10_040,
            recordingFirstFrameAtMs: 15_100, shotStartedAtMs: 10_000
        )
        #expect(ok.calibrationState == .calibrated)
        #expect(ok.rttMs == 40)
        #expect(ok.clockOffsetMs == 5_000)
        #expect(ok.videoStartOffsetMs == 100)

        // Exact boundary 250ms -> still calibrated
        let boundary = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_125, t2: 15_125, t3: 10_250,
            recordingFirstFrameAtMs: 15_200, shotStartedAtMs: 10_000
        )
        #expect(boundary.calibrationState == .calibrated)
        #expect(boundary.rttMs == 250)
        #expect(boundary.videoStartOffsetMs == 200)

        // Server dwell subtraction: total t3-t0 is 280ms, server dwell t2-t1 is 240ms -> network RTT is 40ms
        let withDwell = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_020, t2: 15_260, t3: 10_280,
            recordingFirstFrameAtMs: 15_150, shotStartedAtMs: 10_000
        )
        #expect(withDwell.calibrationState == .calibrated)
        #expect(withDwell.rttMs == 40)
        #expect(withDwell.clockOffsetMs == 5_000)
        #expect(withDwell.videoStartOffsetMs == 150)

        // High RTT (>250ms) -> uncalibrated
        let slow = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_150, t2: 15_150, t3: 10_300,
            recordingFirstFrameAtMs: 15_200, shotStartedAtMs: 10_000
        )
        #expect(slow.calibrationState == .uncalibrated)
        #expect(slow.rttMs == 300)

        // Missing recordingFirstFrameAtMs -> uncalibrated
        let missingFrame = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_010, t2: 15_010, t3: 10_020,
            recordingFirstFrameAtMs: nil, shotStartedAtMs: 10_000
        )
        #expect(missingFrame.calibrationState == .uncalibrated)
        #expect(missingFrame.videoStartOffsetMs == 0)

        // Clock jump backward (t3 < t0) -> uncalibrated
        let backwards = ShotCameraTimeCalibration.computeOffset(
            t0: 10_500, t1: 15_010, t2: 15_010, t3: 10_400,
            recordingFirstFrameAtMs: 15_100, shotStartedAtMs: 10_000
        )
        #expect(backwards.calibrationState == .uncalibrated)
    }

    @Test("Review Focus #2: COMPANION_INACTIVE blocks snapshot/start/stop with 409 while allowing info and pending clip Range download + delete")
    func testCompanionInactiveBlocksCaptureButAllowsPendingClipDownload() async throws {
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)

        // Populate a deterministic 3.2 MB pending clip (requires 3 chunks of <=1.5 MiB)
        let clipId = "clip_pending_3200k"
        let block = Data((0..<4_000).map { UInt8(($0 &* 31 &+ 7) & 0xFF) })
        var clipBytes = Data()
        clipBytes.reserveCapacity(3_200_000)
        for _ in 0..<800 {
            clipBytes.append(block)
        }
        let expectedSha256 = SyncSigner.sha256Hex(clipBytes)
        await fakeDelegate.storeClip(clipId: clipId, shotId: "shot_42", data: clipBytes)

        let identity = LanWireIdentity.forMode(.mock, deviceClass: .iPhone, customAlias: "Bar iPhone")
        let host = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { identity },
            clock: { clock.now() }
        )

        let server = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: await host.makeRequestHandler()
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let client = ShotCameraClient(nowMs: { clock.now() })
        let unauthEndpoint = ShotCameraEndpoint(
            host: "127.0.0.1",
            port: Int(port),
            kind: .iphoneCompanion,
            mode: .clip,
            auth: .none
        )

        // 1. Pair via 6-digit PIN
        let pinInfo = await host.generatePin()
        let paired = try await client.pairWithPin(
            endpoint: unauthEndpoint,
            pin: pinInfo.pin,
            clientDeviceName: "Bar iPad",
            clientId: "ipad-bar-1"
        )
        #expect(paired.authToken.isEmpty == false)
        let pairedEndpoint = ShotCameraEndpoint.pairedCompanion(paired)

        // 2. While companionActive == true, snapshot and start succeed (200)
        await host.setCompanionActive(true)
        let snap = try await client.fetchSnapshot(
            endpoint: pairedEndpoint,
            options: ShotCameraSnapshotOptions(lens: "2x", torch: .medium, focusX: 0.5, focusY: 0.5)
        )
        #expect(!snap.isEmpty)

        await fakeDelegate.setNextClipId("clip_active_ok")
        let startResult = try await client.startRecording(
            endpoint: pairedEndpoint,
            request: ShotCameraStartRequest(shotId: "shot_active", shotStartedAtMs: clock.now())
        )
        #expect(startResult.clipId == "clip_active_ok")
        #expect(startResult.calibrationState == .calibrated)

        // 3. Flip companionActive -> false (user exited full-screen Companion view!)
        await host.setCompanionActive(false)

        // Assert /snapshot, /start, /stop all fail closed with HTTP 409 COMPANION_INACTIVE
        let snapResp = try await LoopbackHTTPClient.send(
            port: port,
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            headers: makeSignedRawHeaders(
                clientId: paired.clientId,
                authToken: paired.authToken,
                method: "GET",
                path: ShotCameraProtocol.pathSnapshot,
                timestampMs: clock.now()
            )
        )
        #expect(snapResp.statusCode == 409)
        #expect(snapResp.bodyUTF8.contains(ShotCameraProtocol.errCompanionInactive))

        let startBody = try ShotCameraDTOCodec.encode(
            ShotCameraStartRequest(shotId: "shot_blocked", shotStartedAtMs: clock.now())
        )
        let startResp = try await LoopbackHTTPClient.send(
            port: port,
            method: "POST",
            path: ShotCameraProtocol.pathStart,
            headers: makeSignedRawHeaders(
                clientId: paired.clientId,
                authToken: paired.authToken,
                method: "POST",
                path: ShotCameraProtocol.pathStart,
                timestampMs: clock.now(),
                body: startBody,
                extra: ["Content-Type": "application/json"]
            ),
            body: startBody
        )
        #expect(startResp.statusCode == 409)
        #expect(startResp.bodyUTF8.contains(ShotCameraProtocol.errCompanionInactive))

        let stopBody = try ShotCameraDTOCodec.encode(
            ShotCameraStopRequest(clipId: clipId, shotId: "shot_42", tailMs: 2500)
        )
        let stopResp = try await LoopbackHTTPClient.send(
            port: port,
            method: "POST",
            path: ShotCameraProtocol.pathStop,
            headers: makeSignedRawHeaders(
                clientId: paired.clientId,
                authToken: paired.authToken,
                method: "POST",
                path: ShotCameraProtocol.pathStop,
                timestampMs: clock.now(),
                body: stopBody,
                extra: ["Content-Type": "application/json"]
            ),
            body: stopBody
        )
        #expect(stopResp.statusCode == 409)
        #expect(stopResp.bodyUTF8.contains(ShotCameraProtocol.errCompanionInactive))

        // Client API maps 409 COMPANION_INACTIVE to ShotCameraClientError.companionInactive
        await #expect(throws: ShotCameraClientError.self) {
            _ = try await client.fetchSnapshot(endpoint: pairedEndpoint)
        }

        // 4. GET /v1/camera/info MUST still succeed and report companionActive == false
        let infoResp = try await client.fetchInfo(endpoint: pairedEndpoint)
        #expect(infoResp.companionActive == false)
        #expect(infoResp.pairedWithClient == true)

        // 5. Pending clip chunked Range download (3 chunks <= 1.5 MiB) + SHA-256 verify + DELETE MUST succeed!
        let destDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shot-cam-dl-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destDir) }
        let destURL = destDir.appendingPathComponent("shot_42.mp4")

        let downloaded = try await client.downloadClip(
            endpoint: pairedEndpoint,
            clipId: clipId,
            shotId: "shot_42",
            destinationURL: destURL
        )
        #expect(downloaded.sha256 == expectedSha256)
        #expect(downloaded.sizeBytes == 3_200_000)
        #expect(downloaded.chunkCount == 3)
        #expect(downloaded.deletedFromServer == true)
        #expect(try Data(contentsOf: destURL) == clipBytes)
        #expect(await fakeDelegate.deletedClipIds.contains(clipId))
    }

    @Test("Open dev camera allows Bearer token and explicit no-auth on private LAN, while iPhone companion rejects unauthenticated")
    func testOpenCameraAuthVsCompanionAuth() async throws {
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)
        let companionHost = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { LanWireIdentity.forMode(.live, deviceClass: .iPhone) },
            clock: { clock.now() }
        )
        await companionHost.setCompanionActive(true)

        let companionServer = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: await companionHost.makeRequestHandler()
        )
        let companionPort = try await companionServer.start()
        defer { Task { await companionServer.stop() } }

        // 1. Unauthenticated call to iPhone companion server MUST fail with 401 UNAUTHORIZED
        let unauthCompanionResp = try await LoopbackHTTPClient.send(
            port: companionPort,
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot
        )
        #expect(unauthCompanionResp.statusCode == 401)
        #expect(unauthCompanionResp.bodyUTF8.contains(ShotCameraProtocol.errUnauthorized))

        // 2. Open dev camera server capturing Authorization headers
        let capture = HeaderCaptureBox()
        let tinyJpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let openServer = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: { req in
                await capture.record(path: req.path, authorization: req.header("Authorization"))
                return .response(HTTPResponse(statusCode: 200, contentType: "image/jpeg", body: tinyJpeg))
            }
        )
        let openPort = try await openServer.start()
        defer { Task { await openServer.stop() } }

        let client = ShotCameraClient(nowMs: { clock.now() })

        // With Bearer token
        let bearerEndpoint = ShotCameraEndpoint.openCamera(
            host: "127.0.0.1",
            port: Int(openPort),
            mode: .clip,
            bearerToken: "dev-secret-123"
        )
        let snap1 = try await client.fetchSnapshot(endpoint: bearerEndpoint)
        #expect(snap1 == tinyJpeg)

        // With empty token (explicit no-auth on private LAN)
        let noAuthEndpoint = ShotCameraEndpoint.openCamera(
            host: "127.0.0.1",
            port: Int(openPort),
            mode: .clip,
            bearerToken: ""
        )
        let snap2 = try await client.fetchSnapshot(endpoint: noAuthEndpoint)
        #expect(snap2 == tinyJpeg)

        let capturedHeaders = await capture.capturedAuthorizationHeaders
        #expect(capturedHeaders.count == 2)
        #expect(capturedHeaders[0] == "Bearer dev-secret-123")
        #expect(capturedHeaders[1] == nil)

        // 3. Public IP host is blocked client-side before any network I/O
        let publicEndpoint = ShotCameraEndpoint.openCamera(host: "8.8.8.8", port: 8080, bearerToken: "leak-guard")
        await #expect(throws: ShotCameraClientError.disallowedHost("8.8.8.8")) {
            _ = try await client.fetchSnapshot(endpoint: publicEndpoint)
        }
    }

    @Test("snapshot_bridge tolerates 404/501 on start and stop while polling JPEG frames")
    func testSnapshotBridge404And501Tolerance() async throws {
        let clock = ShotCamTestClock(1_750_000_100_000)
        let tinyJpeg = Data([0xFF, 0xD8, 0xAA, 0xBB, 0xFF, 0xD9])

        let minimalEspServer = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: { req in
                if req.method == "GET" && req.path == ShotCameraProtocol.pathSnapshot {
                    return .response(HTTPResponse(statusCode: 200, contentType: "image/jpeg", body: tinyJpeg))
                }
                if req.method == "POST" && req.path == ShotCameraProtocol.pathStart {
                    return .response(HTTPResponse.error(statusCode: 404, code: "NOT_FOUND"))
                }
                if req.method == "POST" && req.path == ShotCameraProtocol.pathStop {
                    return .response(HTTPResponse.error(statusCode: 501, code: "NOT_IMPLEMENTED"))
                }
                return .response(HTTPResponse.error(statusCode: 404, code: "NOT_FOUND"))
            }
        )
        let port = try await minimalEspServer.start()
        defer { Task { await minimalEspServer.stop() } }

        let client = ShotCameraClient(nowMs: { clock.now() })
        let bridgeEndpoint = ShotCameraEndpoint.openCamera(
            host: "127.0.0.1",
            port: Int(port),
            mode: .snapshotBridge,
            bearerToken: nil
        )

        let started = try await client.startRecording(
            endpoint: bridgeEndpoint,
            request: ShotCameraStartRequest(shotId: "shot_esp32", shotStartedAtMs: clock.now())
        )
        #expect(started.snapshotBridgeNoOp == true)
        #expect(started.calibrationState == .calibrated)

        let polled = try await client.pollSnapshotFrame(endpoint: bridgeEndpoint)
        #expect(polled.jpegData == tinyJpeg)
        #expect(polled.receivedAtMs == clock.now())

        let stopped = try await client.stopRecordingOnly(
            endpoint: bridgeEndpoint,
            request: ShotCameraStopRequest(clipId: started.clipId, shotId: "shot_esp32")
        )
        #expect(stopped == nil)
    }

    @Test("HMAC auth enforces clock skew, nonce replay protection, and 5-failure PIN lockout + interactive approval")
    func testSecurityGuardsAndInteractivePairing() async throws {
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)
        let host = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { LanWireIdentity.forMode(.live, deviceClass: .iPhone) },
            clock: { clock.now() }
        )
        await host.setCompanionActive(true)

        // 1. 5 consecutive wrong PINs trigger 429 lockout
        let validPin = await host.generatePin().pin
        for attempt in 1...5 {
            let body = try ShotCameraDTOCodec.encode(ShotCameraPairCompleteRequest(
                clientId: "brute-client",
                clientDeviceName: "Attacker",
                pin: "000000" == validPin ? "111111" : "000000"
            ))
            let resp = await host.handle(HTTPRequest(
                method: "POST",
                path: ShotCameraProtocol.pathPairComplete,
                remoteAddress: "192.168.1.99",
                body: body
            ))
            if attempt < 5 {
                #expect(resp.statusCode == 403)
            } else {
                #expect(resp.statusCode == 429)
                #expect(resp.extraHeaders["Retry-After"] != nil)
            }
        }
        // Even the real PIN is blocked while locked out
        let lockedBody = try ShotCameraDTOCodec.encode(ShotCameraPairCompleteRequest(
            clientId: "brute-client",
            clientDeviceName: "Attacker",
            pin: validPin
        ))
        let lockedResp = await host.handle(HTTPRequest(
            method: "POST",
            path: ShotCameraProtocol.pathPairComplete,
            remoteAddress: "192.168.1.99",
            body: lockedBody
        ))
        #expect(lockedResp.statusCode == 429)

        // 2. Interactive PIN-less pairing & one-shot authToken delivery
        let reqBody = try ShotCameraDTOCodec.encode(ShotCameraPairRequest(
            clientId: "ipad-interactive",
            clientAppId: LanWireIdentity.liveServerAppId,
            clientDeviceName: "Living Room iPad"
        ))
        let pairReqResp = await host.handle(HTTPRequest(
            method: "POST",
            path: ShotCameraProtocol.pathPairRequest,
            remoteAddress: "192.168.1.20",
            body: reqBody
        ))
        #expect(pairReqResp.statusCode == 200)
        let pending = try ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: pairReqResp.body)
        #expect(pending.status == SyncProtocol.pairStatusPending)
        #expect(await host.pendingPairRequests().count == 1)

        let approvedClient = try await host.approvePendingPair(pairSessionId: pending.pairSessionId)
        #expect(approvedClient != nil)

        let poll1 = await host.handle(HTTPRequest(
            method: "GET",
            path: ShotCameraProtocol.pairStatusPath(for: pending.pairSessionId),
            query: "clientId=ipad-interactive"
        ))
        let poll1Decoded = try ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: poll1.body)
        #expect(poll1Decoded.status == SyncProtocol.pairStatusApproved)
        let issuedToken = try #require(poll1Decoded.authToken)
        #expect(!issuedToken.isEmpty)

        // Second poll MUST NOT re-deliver authToken
        let poll2 = await host.handle(HTTPRequest(
            method: "GET",
            path: ShotCameraProtocol.pairStatusPath(for: pending.pairSessionId),
            query: "clientId=ipad-interactive"
        ))
        let poll2Decoded = try ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: poll2.body)
        #expect(poll2Decoded.authToken == nil)

        // 3. Clock skew > 300s -> 401 CLOCK_SKEW
        let skewedHeaders = makeSignedRawHeaders(
            clientId: "ipad-interactive",
            authToken: issuedToken,
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            timestampMs: clock.now() - 400_000
        )
        let skewResp = await host.handle(HTTPRequest(
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            headers: skewedHeaders
        ))
        #expect(skewResp.statusCode == 401)
        #expect(String(data: skewResp.body, encoding: .utf8)?.contains(ShotCameraProtocol.errClockSkew) == true)

        // 4. Valid request succeeds once, then replaying exact nonce -> 401 REPLAY_NONCE
        let fixedNonce = "abcdef0123456789"
        let validHeaders = makeSignedRawHeaders(
            clientId: "ipad-interactive",
            authToken: issuedToken,
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            timestampMs: clock.now(),
            nonce: fixedNonce
        )
        let firstSnap = await host.handle(HTTPRequest(
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            headers: validHeaders
        ))
        #expect(firstSnap.statusCode == 200)

        let replayedSnap = await host.handle(HTTPRequest(
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            headers: validHeaders
        ))
        #expect(replayedSnap.statusCode == 401)
        #expect(String(data: replayedSnap.body, encoding: .utf8)?.contains(ShotCameraProtocol.errReplayNonce) == true)
    }

    @Test("Spool enforces 5-clip cap & 24h TTL, and recording enforces 180s failsafe")
    func testSpoolEvictionAnd180sFailsafe() async throws {
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)
        let host = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { LanWireIdentity.forMode(.mock, deviceClass: .iPhone) },
            clock: { clock.now() }
        )

        // Pair one controller
        let token = SyncSigner.generateAuthToken()
        try await secrets.savePairedClient(ShotCameraPairedClient(
            clientId: "cli-1",
            authToken: token,
            pairedAtMs: clock.now()
        ))

        // 1. Register 6 clips -> oldest evicted via delegate.deleteClip (cap = 5)
        for i in 1...6 {
            let cid = "clip_\(i)"
            await fakeDelegate.storeClip(clipId: cid, data: Data([UInt8(i)]))
            await host.registerSpooledClip(clipId: cid, shotId: "s\(i)", createdAtMs: clock.now())
            clock.advance(by: 1_000)
        }
        #expect(await host.spooledClipIds() == ["clip_2", "clip_3", "clip_4", "clip_5", "clip_6"])
        #expect(await fakeDelegate.deletedClipIds.contains("clip_1"))

        // 2. Advance > 24 hours -> all 5 remaining clips evicted
        clock.advance(by: ShotCameraProtocol.spoolTTLMs + 10_000)
        let expired = await host.pruneExpiredSpooledClips()
        #expect(expired.count == 5)
        #expect(await host.spooledClipIds().isEmpty)

        // 3. Start recording with default 180s failsafe; verify failsafe stops & spools at +180s
        await host.setCompanionActive(true)
        await fakeDelegate.setNextClipId("clip_failsafe")
        let startBody = try ShotCameraDTOCodec.encode(ShotCameraStartRequest(
            shotId: "shot_orphan",
            shotStartedAtMs: clock.now(),
            maxDurationSeconds: 0 // defaults to 180s
        ))
        let startResp = await host.handle(HTTPRequest(
            method: "POST",
            path: ShotCameraProtocol.pathStart,
            headers: makeSignedRawHeaders(
                clientId: "cli-1",
                authToken: token,
                method: "POST",
                path: ShotCameraProtocol.pathStart,
                timestampMs: clock.now(),
                body: startBody
            ),
            body: startBody
        ))
        #expect(startResp.statusCode == 200)
        #expect(await fakeDelegate.startedRequests.last?.maxDurationSeconds == 180)

        // At 179s, still recording
        clock.advance(by: 179_000)
        #expect(await host.enforceRecordingFailsafeIfExpired() == false)

        // At 180s, failsafe fires -> stops delegate & registers clip in spool
        clock.advance(by: 1_000)
        #expect(await host.enforceRecordingFailsafeIfExpired() == true)
        #expect(await fakeDelegate.stoppedRequests.last?.clipId == "clip_failsafe")
        #expect(await host.spooledClipIds().contains("clip_failsafe"))
    }

    @Test("Finalizing clip polling waits until ready and SHA-256 mismatch aborts cleanly")
    func testFinalizingPollingAndChecksumMismatch() async throws {
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)
        await fakeDelegate.setStopReturnsFinalizingPolls(2)

        let host = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { LanWireIdentity.forMode(.mock, deviceClass: .iPhone) },
            clock: { clock.now() }
        )
        await host.setCompanionActive(true)

        let token = SyncSigner.generateAuthToken()
        try await secrets.savePairedClient(ShotCameraPairedClient(
            clientId: "ipad-1",
            authToken: token,
            pairedAtMs: clock.now()
        ))

        let server = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: await host.makeRequestHandler()
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let client = ShotCameraClient(
            finalizingPollTimeoutMs: 5_000,
            finalizingPollIntervalMs: 30,
            nowMs: { clock.now() }
        )
        let endpoint = ShotCameraEndpoint(
            host: "127.0.0.1",
            port: Int(port),
            kind: .iphoneCompanion,
            mode: .clip,
            auth: .hmac(clientId: "ipad-1", authToken: token)
        )

        let destDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("shot-cam-fin-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destDir) }

        let okURL = destDir.appendingPathComponent("ready.mp4")
        let downloaded = try await client.stopAndDownloadClip(
            endpoint: endpoint,
            clipId: "clip_fin_1",
            shotId: "shot_fin_1",
            tailMs: 2500,
            destinationURL: okURL
        )
        #expect(downloaded.sizeBytes == 64_000)
        #expect(downloaded.deletedFromServer == true)
        #expect(FileManager.default.fileExists(atPath: okURL.path))

        // Corrupt server X-HOYI-File-SHA256 header -> client rejects with checksumMismatch & preserves remote clip
        await fakeDelegate.storeClip(clipId: "clip_bad_sha", data: Data(repeating: 0x11, count: 4096))
        await fakeDelegate.setCorruptHeaderSha256Override(String(repeating: "0", count: 64))
        let badURL = destDir.appendingPathComponent("bad.mp4")
        await #expect(throws: ShotCameraClientError.self) {
            _ = try await client.downloadClip(
                endpoint: endpoint,
                clipId: "clip_bad_sha",
                destinationURL: badURL
            )
        }
        #expect(FileManager.default.fileExists(atPath: badURL.path) == false)
        #expect(await fakeDelegate.deletedClipIds.contains("clip_bad_sha") == false)
    }

    @Test("LanEcosystemCoordinator hosts Shot Camera lifecycle and fails closed companionActive on background")
    func testLanEcosystemCoordinatorShotCameraLifecycle() async throws {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: "shot-cam-coord")
        defer { temp.cleanup() }
        let clock = ShotCamTestClock()
        let preferences = PreferencesStore(sandbox: temp.sandbox)
        let vault = InMemoryCredentialVault()

        let stores = LanDomainStores(
            beanInventory: try BeanInventoryStore(sandbox: temp.sandbox, clock: { clock.now() }),
            beanMetadata: try BeanMetadataStore(sandbox: temp.sandbox, clock: { clock.now() }),
            beanPreparation: try BeanPreparationStore(sandbox: temp.sandbox, clock: { clock.now() }),
            shotHistory: try ShotHistoryStore(sandbox: temp.sandbox),
            brewJournal: try BrewJournalStore(sandbox: temp.sandbox, clock: { clock.now() }),
            shotReviews: ShotReviewAttemptsStore(sandbox: temp.sandbox),
            customCurves: try CustomCurveStore(sandbox: temp.sandbox),
            curveSequences: try CurveSequenceStore(sandbox: temp.sandbox),
            beanSyncLinks: try BeanSyncLinkStore(sandbox: temp.sandbox),
            factoryCatalog: try BundledFactoryCurveCatalog.loadBundled()
        )
        let config = LanEcosystemConfig(
            sandbox: temp.sandbox,
            preferencesStore: preferences,
            credentialVault: vault,
            deviceClass: .iPhone,
            serverVersionName: "1.0.0-test",
            enableBonjour: false,
            loopbackOnly: true,
            preferredBeanShelfPort: 0,
            preferredOpenMcpPort: 0,
            preferredShotCameraPort: 0,
            enableAddressMonitor: false,
            monotonicClockMs: { 10_000 },
            wallClockMs: { clock.now() }
        )

        let coordinator = try LanEcosystemCoordinator(config: config, stores: stores)
        defer { Task { await coordinator.teardownForSandboxSwitch() } }

        await coordinator.start(isForeground: true)
        var snap = await coordinator.currentSnapshot()
        #expect(snap.shotCameraEnabled == false)
        #expect(snap.shotCameraState == .stopped)
        #expect(snap.shotCameraCompanionActive == false)

        // Enable Shot Camera host -> binds loopback port, generates PIN & QR, stays companionActive == false
        try await coordinator.setShotCameraEnabled(true)
        snap = await coordinator.currentSnapshot()
        #expect(snap.shotCameraEnabled == true)
        #expect(snap.shotCameraState.isRunning == true)
        #expect(snap.shotCameraBoundPort != nil)
        #expect(snap.shotCameraPin != nil)
        #expect(snap.shotCameraQrURI?.hasPrefix("openhoyi://cam-pair?") == true)
        #expect(snap.shotCameraCompanionActive == false)
        #expect(snap.isAnyServiceRunning == true)

        // Enter Companion mode -> companionActive becomes true
        await coordinator.setShotCameraCompanionActive(true)
        snap = await coordinator.currentSnapshot()
        #expect(snap.shotCameraCompanionActive == true)

        // Background transition -> MUST force companionActive = false & suspend server
        await coordinator.handleBackgroundTransition(maxDrainSeconds: 2)
        snap = await coordinator.currentSnapshot()
        #expect(snap.shotCameraCompanionActive == false)
        #expect(snap.shotCameraState == .suspendedInBackground)

        // Foreground resume -> restarts server, keeps companionActive == false (never auto-rearms camera!)
        await coordinator.handleForegroundActive()
        snap = await coordinator.currentSnapshot()
        #expect(snap.shotCameraState.isRunning == true)
        #expect(snap.shotCameraCompanionActive == false)
    }

    @Test("Multi-sample min-RTT clock probe rejects Wi-Fi spikes, works while companion inactive, and stop-time firstFrame recovers calibration")
    func testMultiSampleMinRttClockProbeAndStopFirstFrameRecovery() async throws {
        // 1. Pure min-RTT selector picks lowest-RTT sample (true offset = +500ms) over a 280ms asymmetric spike.
        let samples: [ShotCameraClockSample] = [
            // Wi-Fi uplink spike: 260ms up, 20ms down -> raw offset skewed by +120ms, RTT=280ms
            ShotCameraClockSample(t0: 1_000, t1: 1_760, t2: 1_762, t3: 1_282),
            // Clean LAN sample: 4ms up, 4ms down -> exact offset +500ms, RTT=8ms
            ShotCameraClockSample(t0: 2_000, t1: 2_504, t2: 2_505, t3: 2_009),
            // Moderate jitter: 25ms up, 5ms down -> RTT=30ms
            ShotCameraClockSample(t0: 3_000, t1: 3_525, t2: 3_526, t3: 3_031),
        ]
        let best = try #require(ShotCameraTimeCalibration.selectBestClockSample(samples))
        #expect(best.sampleCount == 3)
        #expect(best.rttMs == 8)
        #expect(best.clockOffsetMs == 500)

        // 2. When /start missed firstFrame (nil) due to >650ms cold start, /stop supplying recordingFirstFrameAtMs recovers .calibrated!
        let missingStart = ShotCameraTimeCalibration.computeOffsetWithKnownClock(
            clockOffsetMs: best.clockOffsetMs,
            rttMs: best.rttMs,
            recordingFirstFrameAtMs: nil,
            shotStartedAtMs: 10_000
        )
        #expect(missingStart.calibrationState == .uncalibrated)

        let recoveredFromStop = ShotCameraTimeCalibration.computeOffsetWithKnownClock(
            clockOffsetMs: best.clockOffsetMs,
            rttMs: best.rttMs,
            recordingFirstFrameAtMs: 11_320, // server clock (+500ms ahead) -> client clock 10_820 -> offset +820ms
            shotStartedAtMs: 10_000
        )
        #expect(recoveredFromStop.calibrationState == .calibrated)
        #expect(recoveredFromStop.videoStartOffsetMs == 820)

        // 3. Legacy ShotCameraStopResponse JSON omitting recordingFirstFrameAtMs decodes backward-compatibly as nil.
        let legacyStopJSON = Data(#"{"clipId":"c1","codec":"h264","durationMs":10000,"fps":30,"height":720,"sha256":"abc","sizeBytes":100,"status":"ready","width":1280}"#.utf8)
        let decodedLegacy = try ShotCameraDTOCodec.decode(ShotCameraStopResponse.self, from: legacyStopJSON)
        #expect(decodedLegacy.recordingFirstFrameAtMs == nil)

        // 4. Live loopback GET /v1/camera/time works even when companionActive == false & probeClockOffset succeeds.
        let clock = ShotCamTestClock()
        let vault = InMemoryCredentialVault()
        let secrets = try ShotCameraSecretsStore(vault: vault)
        let fakeDelegate = FakeShotCameraDelegate(clock: clock)
        let host = ShotCameraServerHost(
            secretsStore: secrets,
            delegate: fakeDelegate,
            identityProvider: { LanWireIdentity.forMode(.live, deviceClass: .iPhone) },
            clock: { clock.now() }
        )
        await host.setCompanionActive(false)

        let server = HoyiNWHTTPServer(
            config: HoyiNWHTTPServerConfig(
                serviceKind: .shotCamera,
                preferredPort: 0,
                allowEphemeralFallback: true,
                limits: .shotCamera,
                bonjour: nil,
                loopbackOnly: true
            ),
            handler: await host.makeRequestHandler()
        )
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let client = ShotCameraClient(nowMs: { clock.now() })
        let endpoint = ShotCameraEndpoint(host: "127.0.0.1", port: Int(port), kind: .iphoneCompanion, mode: .clip, auth: .none)
        let probe = await client.probeClockOffset(endpoint: endpoint, sampleCount: 3)
        let validProbe = try #require(probe)
        #expect(validProbe.sampleCount == 3)
        #expect(validProbe.rttMs <= ShotCameraProtocol.calibratedMaxRttMs)
    }
}
