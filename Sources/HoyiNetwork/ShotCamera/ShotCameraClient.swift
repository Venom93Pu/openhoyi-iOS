import CryptoKit
import Foundation
import HoyiData

// MARK: - RTT Midpoint Time Calibration

public struct ShotCameraCalibrationResult: Equatable, Hashable, Sendable {
    public let clockOffsetMs: Int64
    public let videoStartOffsetMs: Int64
    public let rttMs: Int64
    public let calibrationState: ShotCameraCalibrationState

    public init(
        clockOffsetMs: Int64,
        videoStartOffsetMs: Int64,
        rttMs: Int64,
        calibrationState: ShotCameraCalibrationState
    ) {
        self.clockOffsetMs = clockOffsetMs
        self.videoStartOffsetMs = videoStartOffsetMs
        self.rttMs = rttMs
        self.calibrationState = calibrationState
    }
}

public struct ShotCameraClockSample: Equatable, Hashable, Sendable {
    public let t0: Int64
    public let t1: Int64
    public let t2: Int64
    public let t3: Int64

    public init(t0: Int64, t1: Int64, t2: Int64, t3: Int64) {
        self.t0 = t0
        self.t1 = t1
        self.t2 = t2
        self.t3 = t3
    }

    public var effectiveRttMs: Int64? {
        guard t3 >= t0 else { return nil }
        let rawRtt = t3 - t0
        let serverDwell = t2 >= t1 ? (t2 - t1) : 0
        return serverDwell <= rawRtt ? (rawRtt - serverDwell) : rawRtt
    }

    public var clockOffsetMs: Int64 {
        ((t1 - t0) + (t2 - t3)) / 2
    }
}

public struct ShotCameraClockProbeResult: Equatable, Hashable, Sendable {
    public let clockOffsetMs: Int64
    public let rttMs: Int64
    public let sampleCount: Int

    public init(clockOffsetMs: Int64, rttMs: Int64, sampleCount: Int) {
        self.clockOffsetMs = clockOffsetMs
        self.rttMs = rttMs
        self.sampleCount = sampleCount
    }
}

/// Computes LAN clock offset and video start alignment using NTP-style RTT midpoint math:
/// `clockOffsetMs = ((t1 - t0) + (t2 - t3)) / 2`
/// `videoStartOffsetMs = (recordingFirstFrameAtMs - clockOffsetMs) - shotStartedAtMs`
/// Marks `.calibrated` strictly when `recordingFirstFrameAtMs != nil` and `rttMs <= maxCalibratedRttMs` (default `250 ms`).
public enum ShotCameraTimeCalibration {
    /// Selects the valid clock probe sample with the lowest effective RTT to reject LAN Wi-Fi jitter spikes.
    public static func selectBestClockSample(_ samples: [ShotCameraClockSample]) -> ShotCameraClockProbeResult? {
        var best: (sample: ShotCameraClockSample, rtt: Int64)?
        var validCount = 0
        for sample in samples {
            guard let rtt = sample.effectiveRttMs else { continue }
            validCount += 1
            if let current = best {
                if rtt < current.rtt {
                    best = (sample, rtt)
                }
            } else {
                best = (sample, rtt)
            }
        }
        guard let chosen = best else { return nil }
        return ShotCameraClockProbeResult(
            clockOffsetMs: chosen.sample.clockOffsetMs,
            rttMs: chosen.rtt,
            sampleCount: validCount
        )
    }

    /// Computes video start offset from a previously probed min-RTT clock offset.
    public static func computeOffsetWithKnownClock(
        clockOffsetMs: Int64,
        rttMs: Int64,
        recordingFirstFrameAtMs: Int64?,
        shotStartedAtMs: Int64,
        maxCalibratedRttMs: Int64 = ShotCameraProtocol.calibratedMaxRttMs
    ) -> ShotCameraCalibrationResult {
        guard let firstFrameAtMs = recordingFirstFrameAtMs else {
            return ShotCameraCalibrationResult(
                clockOffsetMs: clockOffsetMs,
                videoStartOffsetMs: 0,
                rttMs: max(0, rttMs),
                calibrationState: .uncalibrated
            )
        }
        let videoStartOffsetMs = (firstFrameAtMs - clockOffsetMs) - shotStartedAtMs
        let clampedRtt = max(0, rttMs)
        let state: ShotCameraCalibrationState = clampedRtt <= maxCalibratedRttMs ? .calibrated : .uncalibrated
        return ShotCameraCalibrationResult(
            clockOffsetMs: clockOffsetMs,
            videoStartOffsetMs: videoStartOffsetMs,
            rttMs: clampedRtt,
            calibrationState: state
        )
    }

    public static func computeOffset(
        t0: Int64,
        t1: Int64,
        t2: Int64,
        t3: Int64,
        recordingFirstFrameAtMs: Int64?,
        shotStartedAtMs: Int64,
        maxCalibratedRttMs: Int64 = ShotCameraProtocol.calibratedMaxRttMs
    ) -> ShotCameraCalibrationResult {
        guard t3 >= t0 else {
            return ShotCameraCalibrationResult(
                clockOffsetMs: 0,
                videoStartOffsetMs: 0,
                rttMs: 0,
                calibrationState: .uncalibrated
            )
        }

        let rawRtt = t3 - t0
        let serverDwell = t2 >= t1 ? (t2 - t1) : 0
        let effectiveRtt = serverDwell <= rawRtt ? (rawRtt - serverDwell) : rawRtt

        let leg1 = t1 - t0
        let leg2 = t2 - t3
        let clockOffsetMs = (leg1 + leg2) / 2

        guard let firstFrameAtMs = recordingFirstFrameAtMs else {
            return ShotCameraCalibrationResult(
                clockOffsetMs: clockOffsetMs,
                videoStartOffsetMs: 0,
                rttMs: effectiveRtt,
                calibrationState: .uncalibrated
            )
        }

        let videoStartOffsetMs = (firstFrameAtMs - clockOffsetMs) - shotStartedAtMs
        let state: ShotCameraCalibrationState = effectiveRtt <= maxCalibratedRttMs ? .calibrated : .uncalibrated
        return ShotCameraCalibrationResult(
            clockOffsetMs: clockOffsetMs,
            videoStartOffsetMs: videoStartOffsetMs,
            rttMs: effectiveRtt,
            calibrationState: state
        )
    }
}

// MARK: - Endpoint, Auth & Result Models

public enum ShotCameraAuthMode: Equatable, Hashable, Sendable {
    case hmac(clientId: String, authToken: String)
    case bearer(token: String)
    case none
}

public struct ShotCameraEndpoint: Equatable, Hashable, Sendable {
    public let host: String
    public let port: Int
    public let kind: ShotCameraDeviceKind
    public let mode: ShotCameraCaptureMode
    public let auth: ShotCameraAuthMode
    public let serverId: String?
    public let deviceName: String?

    public init(
        host: String,
        port: Int,
        kind: ShotCameraDeviceKind = .iphoneCompanion,
        mode: ShotCameraCaptureMode = .clip,
        auth: ShotCameraAuthMode = .none,
        serverId: String? = nil,
        deviceName: String? = nil
    ) {
        self.host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        self.port = port
        self.kind = kind
        self.mode = mode
        self.auth = auth
        self.serverId = serverId
        self.deviceName = deviceName
    }

    public static func pairedCompanion(_ paired: ShotCameraPairedHost) -> ShotCameraEndpoint {
        ShotCameraEndpoint(
            host: paired.host,
            port: paired.port,
            kind: paired.kind,
            mode: paired.mode,
            auth: .hmac(clientId: paired.clientId, authToken: paired.authToken),
            serverId: paired.serverId,
            deviceName: paired.deviceName
        )
    }

    public static func openCamera(
        host: String,
        port: Int,
        mode: ShotCameraCaptureMode = .clip,
        bearerToken: String? = nil,
        deviceName: String? = nil
    ) -> ShotCameraEndpoint {
        let trimmed = bearerToken?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let auth: ShotCameraAuthMode = trimmed.isEmpty ? .none : .bearer(token: trimmed)
        return ShotCameraEndpoint(
            host: host,
            port: port,
            kind: .openCamera,
            mode: mode,
            auth: auth,
            serverId: nil,
            deviceName: deviceName
        )
    }
}

public struct ShotCameraCalibratedStartResult: Equatable, Hashable, Sendable {
    public let clipId: String
    public let shotId: String
    public let clockOffsetMs: Int64
    public let videoStartOffsetMs: Int64
    public let rttMs: Int64
    public let calibrationState: ShotCameraCalibrationState
    public let snapshotBridgeNoOp: Bool

    public init(
        clipId: String,
        shotId: String,
        clockOffsetMs: Int64,
        videoStartOffsetMs: Int64,
        rttMs: Int64,
        calibrationState: ShotCameraCalibrationState,
        snapshotBridgeNoOp: Bool = false
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.clockOffsetMs = clockOffsetMs
        self.videoStartOffsetMs = videoStartOffsetMs
        self.rttMs = rttMs
        self.calibrationState = calibrationState
        self.snapshotBridgeNoOp = snapshotBridgeNoOp
    }
}

public struct ShotCameraDownloadProgress: Equatable, Hashable, Sendable {
    public let bytesReceived: Int64
    public let totalBytes: Int64
    public let completedChunks: Int

    public init(bytesReceived: Int64, totalBytes: Int64, completedChunks: Int) {
        self.bytesReceived = bytesReceived
        self.totalBytes = totalBytes
        self.completedChunks = completedChunks
    }
}

public struct ShotCameraDownloadedClip: Equatable, Hashable, Sendable {
    public let clipId: String
    public let shotId: String
    public let destinationURL: URL
    public let durationMs: Int64
    public let sizeBytes: Int64
    public let sha256: String
    public let width: Int
    public let height: Int
    public let fps: Double
    public let codec: String
    public let chunkCount: Int
    public let deletedFromServer: Bool
    public let recordingFirstFrameAtMs: Int64?

    public init(
        clipId: String,
        shotId: String,
        destinationURL: URL,
        durationMs: Int64,
        sizeBytes: Int64,
        sha256: String,
        width: Int,
        height: Int,
        fps: Double,
        codec: String,
        chunkCount: Int,
        deletedFromServer: Bool,
        recordingFirstFrameAtMs: Int64? = nil
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.destinationURL = destinationURL
        self.durationMs = durationMs
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
        self.width = width
        self.height = height
        self.fps = fps
        self.codec = codec
        self.chunkCount = chunkCount
        self.deletedFromServer = deletedFromServer
        self.recordingFirstFrameAtMs = recordingFirstFrameAtMs
    }
}

public enum ShotCameraClientError: Error, Equatable, Sendable {
    case disallowedHost(String)
    case invalidPort(Int)
    case unreachable(String)
    case unauthorized(String)
    case clockSkew(String)
    case replayNonce(String)
    case companionInactive(String)
    case busyRecording(String)
    case rateLimited(retryAfterSeconds: Int)
    case pairRejected(String)
    case pairExpired
    case notFound(String)
    case finalizingTimeout
    case clipFailed(String)
    case payloadTooLarge(Int)
    case checksumMismatch(expected: String, actual: String)
    case invalidResponse(String)
    case protocolError(statusCode: Int, code: String, message: String)
}

// MARK: - Zero-Redirect Session Delegate

private final class ShotCameraNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

// MARK: - ShotCameraClient Actor

/// Ephemeral, zero-redirect LAN HTTP client for `OpenHOYI Shot Camera v1`.
/// Enforces `ShotCameraLanAddressPolicy` (RFC1918 + `169.254.0.0/16` + `127.0.0.1` only),
/// supports companion HMAC signing and open-camera optional Bearer/no-auth, RTT midpoint time calibration,
/// `1.5 MiB` HTTP `Range` chunked downloads with SHA-256 verification and `DELETE` cleanup,
/// and `snapshot_bridge` polling with 404/501 start/stop tolerance.
public actor ShotCameraClient {
    private let session: URLSession
    private let delegate: ShotCameraNoRedirectDelegate
    private let nowMs: @Sendable () -> Int64
    private let finalizingPollTimeoutMs: Int64
    private let finalizingPollIntervalMs: Int64

    public init(
        requestTimeoutSeconds: TimeInterval = 15,
        resourceTimeoutSeconds: TimeInterval = 60,
        finalizingPollTimeoutMs: Int64 = ShotCameraProtocol.finalizingPollTimeoutMs,
        finalizingPollIntervalMs: Int64 = ShotCameraProtocol.finalizingPollIntervalMs,
        nowMs: @escaping @Sendable () -> Int64 = BeanClock.defaultEpochMs
    ) {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = requestTimeoutSeconds
        config.timeoutIntervalForResource = resourceTimeoutSeconds
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let del = ShotCameraNoRedirectDelegate()
        self.delegate = del
        self.session = URLSession(configuration: config, delegate: del, delegateQueue: nil)
        self.finalizingPollTimeoutMs = max(500, finalizingPollTimeoutMs)
        self.finalizingPollIntervalMs = max(25, finalizingPollIntervalMs)
        self.nowMs = nowMs
    }

    deinit {
        session.invalidateAndCancel()
    }

    // MARK: - Discovery & Pairing

    public func fetchInfo(endpoint: ShotCameraEndpoint) async throws -> ShotCameraInfoResponse {
        var req = try buildRequest(
            endpoint: endpoint,
            method: "GET",
            path: ShotCameraProtocol.pathInfo,
            queryItems: [],
            body: Data(),
            authenticated: false
        )
        if case .hmac(let clientId, _) = endpoint.auth, !clientId.isEmpty {
            req.setValue(clientId, forHTTPHeaderField: ShotCameraProtocol.headerClientId)
        }
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        return try decodeDTO(ShotCameraInfoResponse.self, from: data)
    }

    public func pairWithPin(
        endpoint: ShotCameraEndpoint,
        pin: String,
        clientDeviceName: String,
        clientId: String = ShotCameraSecretsStore.generateLocalClientId(),
        clientAppId: String = LanWireIdentity.liveServerAppId
    ) async throws -> ShotCameraPairedHost {
        let cleanedPin = pin.filter(\.isNumber)
        let payload = ShotCameraPairCompleteRequest(
            clientId: clientId,
            clientAppId: clientAppId,
            clientDeviceName: clientDeviceName,
            pin: cleanedPin
        )
        let body = try ShotCameraDTOCodec.encode(payload)
        let req = try buildRequest(
            endpoint: endpoint,
            method: "POST",
            path: ShotCameraProtocol.pathPairComplete,
            queryItems: [],
            body: body,
            authenticated: false,
            contentType: "application/json; charset=utf-8"
        )
        let (data, response) = try await perform(req)
        if response.statusCode == 429 {
            let decoded = try? ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: data)
            let retry = decoded?.retryAfterSeconds
                ?? Int(response.value(forHTTPHeaderField: "Retry-After") ?? "")
                ?? 60
            throw ShotCameraClientError.rateLimited(retryAfterSeconds: max(1, retry))
        }
        if response.statusCode == 403 {
            let decoded = try? ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: data)
            throw ShotCameraClientError.pairRejected(decoded?.message ?? "Invalid or expired PIN")
        }
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        let decoded = try decodeDTO(ShotCameraPairPollResponse.self, from: data)
        guard decoded.status == SyncProtocol.pairStatusApproved,
              let authToken = decoded.authToken, !authToken.isEmpty else {
            throw ShotCameraClientError.pairRejected(decoded.message ?? "Pairing was not approved")
        }

        let info = try? await fetchInfo(endpoint: endpoint)
        let resolvedServerId = decoded.serverId
            ?? info?.serverId
            ?? endpoint.serverId
            ?? "\(endpoint.host):\(endpoint.port)"
        let resolvedName = decoded.deviceName
            ?? info?.deviceName
            ?? endpoint.deviceName
            ?? resolvedServerId

        let now = nowMs()
        return ShotCameraPairedHost(
            serverId: resolvedServerId,
            deviceName: resolvedName,
            host: endpoint.host,
            port: endpoint.port,
            kind: info?.kind ?? endpoint.kind,
            mode: info?.mode ?? endpoint.mode,
            clientId: clientId,
            authToken: authToken,
            serverAppId: info?.serverAppId ?? "",
            serverBuildType: info?.serverBuildType ?? "",
            pairedAtMs: now,
            lastConnectedAtMs: now
        )
    }

    public func requestManualPair(
        endpoint: ShotCameraEndpoint,
        clientId: String,
        clientAppId: String,
        clientDeviceName: String
    ) async throws -> ShotCameraPairPollResponse {
        let body = try ShotCameraDTOCodec.encode(ShotCameraPairRequest(
            clientId: clientId,
            clientAppId: clientAppId,
            clientDeviceName: clientDeviceName
        ))
        let req = try buildRequest(
            endpoint: endpoint,
            method: "POST",
            path: ShotCameraProtocol.pathPairRequest,
            queryItems: [],
            body: body,
            authenticated: false,
            contentType: "application/json; charset=utf-8"
        )
        let (data, response) = try await perform(req)
        if response.statusCode == 429 {
            let decoded = try? ShotCameraDTOCodec.decode(ShotCameraPairPollResponse.self, from: data)
            let retry = decoded?.retryAfterSeconds
                ?? Int(response.value(forHTTPHeaderField: "Retry-After") ?? "")
                ?? 60
            throw ShotCameraClientError.rateLimited(retryAfterSeconds: max(1, retry))
        }
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        return try decodeDTO(ShotCameraPairPollResponse.self, from: data)
    }

    public func pollPairStatus(
        endpoint: ShotCameraEndpoint,
        clientId: String,
        pairSessionId: String
    ) async throws -> ShotCameraPairPollResponse {
        guard ShotCameraProtocol.isValidPairSessionId(pairSessionId) else {
            throw ShotCameraClientError.invalidResponse("Invalid pairSessionId")
        }
        let req = try buildRequest(
            endpoint: endpoint,
            method: "GET",
            path: ShotCameraProtocol.pairStatusPath(for: pairSessionId),
            queryItems: [URLQueryItem(name: "clientId", value: clientId)],
            body: Data(),
            authenticated: false
        )
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        let decoded = try decodeDTO(ShotCameraPairPollResponse.self, from: data)
        if decoded.status == SyncProtocol.pairStatusRejected {
            throw ShotCameraClientError.pairRejected(decoded.message ?? "Pairing rejected")
        }
        if decoded.status == SyncProtocol.pairStatusExpired {
            throw ShotCameraClientError.pairExpired
        }
        return decoded
    }

    // MARK: - Snapshot & Recording Control

    public func fetchSnapshot(
        endpoint: ShotCameraEndpoint,
        options: ShotCameraSnapshotOptions = ShotCameraSnapshotOptions()
    ) async throws -> Data {
        let req = try buildRequest(
            endpoint: endpoint,
            method: "GET",
            path: ShotCameraProtocol.pathSnapshot,
            queryItems: options.queryItems(),
            body: Data(),
            authenticated: true
        )
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        guard data.count <= ShotCameraProtocol.maxSnapshotBytes else {
            throw ShotCameraClientError.payloadTooLarge(data.count)
        }
        return data
    }

    /// Captures a single JPEG frame and stamps controller arrival time for `snapshot_bridge` local muxing.
    public func pollSnapshotFrame(
        endpoint: ShotCameraEndpoint,
        options: ShotCameraSnapshotOptions = ShotCameraSnapshotOptions()
    ) async throws -> (jpegData: Data, receivedAtMs: Int64) {
        let data = try await fetchSnapshot(endpoint: endpoint, options: options)
        return (jpegData: data, receivedAtMs: nowMs())
    }

    /// Probes lightweight `GET /v1/camera/time` multiple times and selects the minimum-RTT sample
    /// to eliminate Wi-Fi jitter spikes and heavy `/start` camera-initialization asymmetry.
    /// Returns `nil` cleanly on `404`/`501` or network errors so legacy peers / open cameras keep working.
    public func probeClockOffset(
        endpoint: ShotCameraEndpoint,
        sampleCount: Int = 3
    ) async -> ShotCameraClockProbeResult? {
        let count = max(1, min(5, sampleCount))
        var samples: [ShotCameraClockSample] = []
        samples.reserveCapacity(count)

        for _ in 0..<count {
            guard let req = try? buildRequest(
                endpoint: endpoint,
                method: "GET",
                path: ShotCameraProtocol.pathTime,
                queryItems: [],
                body: Data(),
                authenticated: false
            ) else {
                break
            }
            let t0 = nowMs()
            guard let (data, response) = try? await perform(req) else {
                continue
            }
            let t3 = nowMs()
            if response.statusCode == 404 || response.statusCode == 501 {
                return nil
            }
            guard response.statusCode == 200,
                  let decoded = try? decodeDTO(ShotCameraTimeResponse.self, from: data) else {
                continue
            }
            samples.append(
                ShotCameraClockSample(
                    t0: t0,
                    t1: decoded.serverReceivedAtMs,
                    t2: decoded.serverRepliedAtMs,
                    t3: t3
                )
            )
        }
        return ShotCameraTimeCalibration.selectBestClockSample(samples)
    }

    /// Starts remote recording and computes multi-sample min-RTT (or `/start` midpoint fallback) time alignment.
    /// In `.snapshotBridge` mode, HTTP `404`/`501` is treated as a non-fatal no-op.
    public func startRecording(
        endpoint: ShotCameraEndpoint,
        request: ShotCameraStartRequest
    ) async throws -> ShotCameraCalibratedStartResult {
        let preProbe: ShotCameraClockProbeResult? = endpoint.mode == .clip
            ? await probeClockOffset(endpoint: endpoint, sampleCount: 3)
            : nil

        let body = try ShotCameraDTOCodec.encode(request)
        let req = try buildRequest(
            endpoint: endpoint,
            method: "POST",
            path: ShotCameraProtocol.pathStart,
            queryItems: [],
            body: body,
            authenticated: true,
            contentType: "application/json; charset=utf-8"
        )
        let t0 = nowMs()
        let (data, response) = try await perform(req)
        let t3 = nowMs()

        if endpoint.mode == .snapshotBridge && (response.statusCode == 404 || response.statusCode == 501) {
            return ShotCameraCalibratedStartResult(
                clipId: "bridge-\(request.shotId)",
                shotId: request.shotId,
                clockOffsetMs: 0,
                videoStartOffsetMs: 0,
                rttMs: max(0, t3 - t0),
                calibrationState: .calibrated,
                snapshotBridgeNoOp: true
            )
        }

        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }

        let startResp = try decodeDTO(ShotCameraStartResponse.self, from: data)
        let startCalibration = ShotCameraTimeCalibration.computeOffset(
            t0: t0,
            t1: startResp.serverReceivedAtMs,
            t2: startResp.serverRepliedAtMs,
            t3: t3,
            recordingFirstFrameAtMs: startResp.recordingFirstFrameAtMs,
            shotStartedAtMs: request.shotStartedAtMs
        )
        let calibration: ShotCameraCalibrationResult
        if let preProbe, preProbe.rttMs <= startCalibration.rttMs || startCalibration.rttMs == 0 {
            calibration = ShotCameraTimeCalibration.computeOffsetWithKnownClock(
                clockOffsetMs: preProbe.clockOffsetMs,
                rttMs: preProbe.rttMs,
                recordingFirstFrameAtMs: startResp.recordingFirstFrameAtMs,
                shotStartedAtMs: request.shotStartedAtMs
            )
        } else {
            calibration = startCalibration
        }
        return ShotCameraCalibratedStartResult(
            clipId: startResp.clipId,
            shotId: startResp.shotId.isEmpty ? request.shotId : startResp.shotId,
            clockOffsetMs: calibration.clockOffsetMs,
            videoStartOffsetMs: calibration.videoStartOffsetMs,
            rttMs: calibration.rttMs,
            calibrationState: calibration.calibrationState,
            snapshotBridgeNoOp: false
        )
    }

    /// Sends `POST /v1/camera/stop` without downloading.
    /// In `.snapshotBridge` mode, HTTP `404`/`501` is treated as a non-fatal no-op returning `nil`.
    @discardableResult
    public func stopRecordingOnly(
        endpoint: ShotCameraEndpoint,
        request: ShotCameraStopRequest
    ) async throws -> ShotCameraStopResponse? {
        let body = try ShotCameraDTOCodec.encode(request)
        let req = try buildRequest(
            endpoint: endpoint,
            method: "POST",
            path: ShotCameraProtocol.pathStop,
            queryItems: [],
            body: body,
            authenticated: true,
            contentType: "application/json; charset=utf-8"
        )
        let (data, response) = try await perform(req)
        if endpoint.mode == .snapshotBridge && (response.statusCode == 404 || response.statusCode == 501) {
            return nil
        }
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        return try decodeDTO(ShotCameraStopResponse.self, from: data)
    }

    public func fetchClipStatus(
        endpoint: ShotCameraEndpoint,
        clipId: String
    ) async throws -> ShotCameraClipStatusResponse {
        guard ShotCameraProtocol.isValidClipId(clipId) else {
            throw ShotCameraClientError.invalidResponse("Invalid clipId")
        }
        let req = try buildRequest(
            endpoint: endpoint,
            method: "GET",
            path: ShotCameraProtocol.clipStatusPath(for: clipId),
            queryItems: [],
            body: Data(),
            authenticated: true
        )
        let (data, response) = try await perform(req)
        guard response.statusCode == 200 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        return try decodeDTO(ShotCameraClipStatusResponse.self, from: data)
    }

    /// Stops recording, waits up to 10s if the clip is still `finalizing`, downloads the full MP4
    /// in `1.5 MiB` HTTP `Range` chunks, verifies `X-HOYI-File-SHA256`, moves atomically into
    /// `destinationURL`, and sends best-effort `DELETE /v1/camera/clip/{clipId}`.
    public func stopAndDownloadClip(
        endpoint: ShotCameraEndpoint,
        clipId: String,
        shotId: String,
        tailMs: Int64 = 0,
        destinationURL: URL,
        onProgress: (@Sendable (ShotCameraDownloadProgress) async -> Void)? = nil
    ) async throws -> ShotCameraDownloadedClip {
        guard let stopResp = try await stopRecordingOnly(
            endpoint: endpoint,
            request: ShotCameraStopRequest(clipId: clipId, shotId: shotId, tailMs: tailMs)
        ) else {
            throw ShotCameraClientError.invalidResponse("Stop returned no clip metadata")
        }

        var durationMs = stopResp.durationMs
        var sizeBytes = stopResp.sizeBytes
        var expectedSha256 = stopResp.sha256
        var width = stopResp.width
        var height = stopResp.height
        var fps = stopResp.fps
        var codec = stopResp.codec
        var recordingFirstFrameAtMs = stopResp.recordingFirstFrameAtMs

        if stopResp.status == .finalizing {
            let ready = try await waitForClipReady(endpoint: endpoint, clipId: clipId)
            durationMs = ready.durationMs
            sizeBytes = ready.sizeBytes
            expectedSha256 = ready.sha256
            width = ready.width
            height = ready.height
            fps = ready.fps
            codec = ready.codec
            if recordingFirstFrameAtMs == nil {
                recordingFirstFrameAtMs = ready.recordingFirstFrameAtMs
            }
        } else if stopResp.status == .failed || stopResp.status == .notFound {
            throw ShotCameraClientError.clipFailed("Remote clip ended in status \(stopResp.status.rawValue)")
        }

        return try await downloadClip(
            endpoint: endpoint,
            clipId: clipId,
            shotId: shotId,
            expectedSizeBytes: sizeBytes > 0 ? sizeBytes : nil,
            expectedSha256: expectedSha256.isEmpty ? nil : expectedSha256,
            durationMs: durationMs,
            width: width,
            height: height,
            fps: fps,
            codec: codec,
            recordingFirstFrameAtMs: recordingFirstFrameAtMs,
            destinationURL: destinationURL,
            onProgress: onProgress
        )
    }

    /// Downloads an already-recorded clip (e.g. pending retry after companion exited full-screen view)
    /// in `1.5 MiB` `Range` chunks, verifies `X-HOYI-File-SHA256`, atomically places it at
    /// `destinationURL`, and deletes the remote spool copy on success.
    public func downloadClip(
        endpoint: ShotCameraEndpoint,
        clipId: String,
        shotId: String = "",
        expectedSizeBytes: Int64? = nil,
        expectedSha256: String? = nil,
        durationMs: Int64 = 0,
        width: Int = 0,
        height: Int = 0,
        fps: Double = 0,
        codec: String = "",
        recordingFirstFrameAtMs: Int64? = nil,
        destinationURL: URL,
        onProgress: (@Sendable (ShotCameraDownloadProgress) async -> Void)? = nil
    ) async throws -> ShotCameraDownloadedClip {
        guard ShotCameraProtocol.isValidClipId(clipId) else {
            throw ShotCameraClientError.invalidResponse("Invalid clipId")
        }

        let parentDir = destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let tempURL = parentDir.appendingPathComponent(".hoyi-cam-dl-\(UUID().uuidString).tmp")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let handle = try FileHandle(forWritingTo: tempURL)
        var handleClosed = false
        defer {
            if !handleClosed {
                try? handle.close()
            }
        }

        let chunkSize = Int64(ShotCameraProtocol.maxDownloadChunkBytes)
        var offset: Int64 = 0
        var resolvedTotalBytes: Int64? = expectedSizeBytes
        var headerSha256: String?
        var hasher = SHA256()
        var chunkCount = 0

        while true {
            let rangeEnd = offset + chunkSize - 1
            var req = try buildRequest(
                endpoint: endpoint,
                method: "GET",
                path: ShotCameraProtocol.clipPath(for: clipId),
                queryItems: [],
                body: Data(),
                authenticated: true
            )
            req.setValue("bytes=\(offset)-\(rangeEnd)", forHTTPHeaderField: "Range")

            let (chunkData, response) = try await perform(req)
            guard response.statusCode == 206 || response.statusCode == 200 else {
                throw mapHTTPError(statusCode: response.statusCode, headers: response, body: chunkData)
            }

            if let shaHeader = response.value(forHTTPHeaderField: ShotCameraProtocol.headerFileSha256)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased(),
               !shaHeader.isEmpty {
                if let existing = headerSha256, existing != shaHeader {
                    throw ShotCameraClientError.checksumMismatch(expected: existing, actual: shaHeader)
                }
                headerSha256 = shaHeader
            }

            if response.statusCode == 206 {
                guard let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
                      let parsed = Self.parseContentRange(contentRange) else {
                    throw ShotCameraClientError.invalidResponse("Missing or invalid Content-Range header")
                }
                guard parsed.start == offset else {
                    throw ShotCameraClientError.invalidResponse("Unexpected Content-Range start \(parsed.start), expected \(offset)")
                }
                if let existingTotal = resolvedTotalBytes, existingTotal != parsed.total {
                    throw ShotCameraClientError.invalidResponse("Inconsistent clip totalBytes \(parsed.total) vs \(existingTotal)")
                }
                resolvedTotalBytes = parsed.total
            } else if response.statusCode == 200 {
                // Full response returned on first request.
                if offset != 0 {
                    throw ShotCameraClientError.invalidResponse("Server ignored Range header at offset \(offset)")
                }
                resolvedTotalBytes = Int64(chunkData.count)
            }

            if chunkData.isEmpty {
                if let total = resolvedTotalBytes, offset >= total {
                    break
                }
                throw ShotCameraClientError.invalidResponse("Received empty chunk before reaching clip end")
            }

            try handle.write(contentsOf: chunkData)
            hasher.update(data: chunkData)
            offset += Int64(chunkData.count)
            chunkCount += 1

            let reportedTotal = resolvedTotalBytes ?? offset
            await onProgress?(ShotCameraDownloadProgress(
                bytesReceived: offset,
                totalBytes: reportedTotal,
                completedChunks: chunkCount
            ))

            if let total = resolvedTotalBytes, offset >= total {
                break
            }
            if response.statusCode == 200 {
                break
            }
        }

        try handle.synchronize()
        try handle.close()
        handleClosed = true

        let actualSha256 = Self.digestToLowerHex(hasher.finalize())
        if let headerSha = headerSha256, headerSha != actualSha256 {
            throw ShotCameraClientError.checksumMismatch(expected: headerSha, actual: actualSha256)
        }
        if let expectedSha = expectedSha256?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !expectedSha.isEmpty,
           expectedSha != actualSha256 {
            throw ShotCameraClientError.checksumMismatch(expected: expectedSha, actual: actualSha256)
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: destinationURL)
        }

        let deleted = (try? await deleteClip(endpoint: endpoint, clipId: clipId)) ?? false

        return ShotCameraDownloadedClip(
            clipId: clipId,
            shotId: shotId,
            destinationURL: destinationURL,
            durationMs: durationMs,
            sizeBytes: offset,
            sha256: actualSha256,
            width: width,
            height: height,
            fps: fps,
            codec: codec,
            chunkCount: chunkCount,
            deletedFromServer: deleted,
            recordingFirstFrameAtMs: recordingFirstFrameAtMs
        )
    }

    @discardableResult
    public func deleteClip(endpoint: ShotCameraEndpoint, clipId: String) async throws -> Bool {
        guard ShotCameraProtocol.isValidClipId(clipId) else {
            throw ShotCameraClientError.invalidResponse("Invalid clipId")
        }
        let req = try buildRequest(
            endpoint: endpoint,
            method: "DELETE",
            path: ShotCameraProtocol.clipPath(for: clipId),
            queryItems: [],
            body: Data(),
            authenticated: true
        )
        let (data, response) = try await perform(req)
        if response.statusCode == 404 {
            return false
        }
        guard response.statusCode == 200 || response.statusCode == 204 else {
            throw mapHTTPError(statusCode: response.statusCode, headers: response, body: data)
        }
        return true
    }

    // MARK: - Internal Request Building & Polling

    private func waitForClipReady(
        endpoint: ShotCameraEndpoint,
        clipId: String
    ) async throws -> ShotCameraClipStatusResponse {
        let deadline = ContinuousClock.now + .milliseconds(finalizingPollTimeoutMs)
        while true {
            let status = try await fetchClipStatus(endpoint: endpoint, clipId: clipId)
            switch status.status {
            case .ready:
                return status
            case .failed, .notFound:
                throw ShotCameraClientError.clipFailed(status.errorMessage ?? "Clip finalization failed")
            case .finalizing:
                if ContinuousClock.now >= deadline {
                    throw ShotCameraClientError.finalizingTimeout
                }
                try await Task.sleep(for: .milliseconds(finalizingPollIntervalMs))
            }
        }
    }

    private func buildRequest(
        endpoint: ShotCameraEndpoint,
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data,
        authenticated: Bool,
        contentType: String? = nil
    ) throws -> URLRequest {
        guard ShotCameraLanAddressPolicy.isAllowedPrivateHost(endpoint.host) else {
            throw ShotCameraClientError.disallowedHost(endpoint.host)
        }
        guard (1...65_535).contains(endpoint.port) else {
            throw ShotCameraClientError.invalidPort(endpoint.port)
        }
        guard let url = ShotCameraLanAddressPolicy.makeURL(
            host: endpoint.host,
            port: endpoint.port,
            path: path,
            queryItems: queryItems
        ) else {
            throw ShotCameraClientError.disallowedHost(endpoint.host)
        }

        var req = URLRequest(url: url)
        req.httpMethod = method.uppercased()
        if !body.isEmpty {
            req.httpBody = body
        }
        if let contentType {
            req.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        req.setValue(String(ShotCameraProtocol.protocolVersion), forHTTPHeaderField: ShotCameraProtocol.headerCameraProtocol)

        if authenticated {
            switch endpoint.auth {
            case .hmac(let clientId, let authToken):
                let ts = nowMs()
                let nonce = SyncSigner.generateNonceHex()
                let signature = SyncSigner.signRequest(
                    authToken: authToken,
                    method: method,
                    path: path,
                    timestampMs: ts,
                    nonce: nonce,
                    body: body
                )
                req.setValue(clientId, forHTTPHeaderField: ShotCameraProtocol.headerClientId)
                req.setValue(String(ts), forHTTPHeaderField: ShotCameraProtocol.headerTimestampMs)
                req.setValue(nonce, forHTTPHeaderField: ShotCameraProtocol.headerNonce)
                req.setValue(signature, forHTTPHeaderField: ShotCameraProtocol.headerSignature)

            case .bearer(let token):
                let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    req.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
                }

            case .none:
                break
            }
        }
        return req
    }

    private func perform(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ShotCameraClientError.unreachable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw ShotCameraClientError.invalidResponse("Non-HTTP response")
        }
        return (data, http)
    }

    private func decodeDTO<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try ShotCameraDTOCodec.decode(type, from: data)
        } catch {
            throw ShotCameraClientError.invalidResponse("JSON decode failed for \(T.self): \(error.localizedDescription)")
        }
    }

    private func mapHTTPError(statusCode: Int, headers: HTTPURLResponse, body: Data) -> ShotCameraClientError {
        let parsed = try? ShotCameraDTOCodec.decode(ShotCameraErrorResponse.self, from: body)
        let code = parsed?.error ?? ""
        let message = parsed?.message ?? (String(data: body, encoding: .utf8) ?? "")

        switch statusCode {
        case 401:
            if code == ShotCameraProtocol.errClockSkew {
                return .clockSkew(message)
            }
            if code == ShotCameraProtocol.errReplayNonce {
                return .replayNonce(message)
            }
            return .unauthorized(message.isEmpty ? "Unauthorized" : message)
        case 404:
            return .notFound(message)
        case 409:
            if code == ShotCameraProtocol.errCompanionInactive {
                return .companionInactive(message)
            }
            if code == ShotCameraProtocol.errBusyRecording {
                return .busyRecording(message)
            }
            return .protocolError(statusCode: 409, code: code, message: message)
        case 413:
            return .payloadTooLarge(body.count)
        case 429:
            let retry = parsed?.retryAfterSeconds
                ?? Int(headers.value(forHTTPHeaderField: "Retry-After") ?? "")
                ?? 60
            return .rateLimited(retryAfterSeconds: max(1, retry))
        default:
            return .protocolError(statusCode: statusCode, code: code, message: message)
        }
    }

    private static func parseContentRange(_ header: String) -> (start: Int64, end: Int64, total: Int64)? {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let rest = String(trimmed.dropFirst("bytes ".count))
        let slashParts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard slashParts.count == 2,
              let total = Int64(slashParts[1].trimmingCharacters(in: .whitespaces)),
              total >= 0 else {
            return nil
        }
        let rangeParts = slashParts[0].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard rangeParts.count == 2,
              let start = Int64(rangeParts[0].trimmingCharacters(in: .whitespaces)),
              let end = Int64(rangeParts[1].trimmingCharacters(in: .whitespaces)),
              start >= 0, end >= start else {
            return nil
        }
        return (start: start, end: end, total: total)
    }

    private static func digestToLowerHex(_ digest: SHA256.Digest) -> String {
        let hex: [UInt8] = Array("0123456789abcdef".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(64)
        for byte in digest {
            out.append(hex[Int(byte >> 4)])
            out.append(hex[Int(byte & 0x0F)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}
