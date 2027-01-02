@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import HoyiData
import HoyiNetwork
import ImageIO

// MARK: - Remote HTTP Shot Camera Source (`clip` & `snapshot_bridge` Modes)

/// Connects over LAN Wi-Fi via `ShotCameraClient` (`OpenHOYI Shot Camera v1`) to either:
/// - An iPhone running OpenHOYI Companion Mode (`clip` mode with HMAC auth + RTT calibration + 1.5 MiB Range download)
/// - An open developer camera (`clip` or `snapshot_bridge` mode, optional Bearer token on private LAN)
actor RemoteHttpShotCameraSource: ShotCameraSource {
    private static let snapshotBridgeIntervalNs: UInt64 = 333_000_000 // ~3 fps
    private static let snapshotBridgeTimescale: CMTimeScale = 1_000

    private struct ActiveRemoteSession {
        let clipId: String
        let shotId: String
        let shotStartedAtMs: Int64
        let endpoint: ShotCameraEndpoint
        let sourceKind: ShotCameraSourceKind
        let sourceDisplayName: String
        let clockOffsetMs: Int64
        let videoStartOffsetMs: Int64
        let calibrationState: ShotMediaCalibrationState
        let calibrationRttMs: Int?
        let bridgeRecorder: SnapshotBridgeRecorder?
    }

    private let client: ShotCameraClient
    private let workingDirectory: URL
    private let endpointProvider: @Sendable () async -> ShotCameraEndpoint?
    private let onDownloadProgress: (@Sendable (ShotCameraDownloadProgress) async -> Void)?

    private var activeSession: ActiveRemoteSession?

    init(
        client: ShotCameraClient,
        sandbox: StorageSandbox,
        endpointProvider: @escaping @Sendable () async -> ShotCameraEndpoint?,
        onDownloadProgress: (@Sendable (ShotCameraDownloadProgress) async -> Void)? = nil
    ) {
        self.client = client
        self.workingDirectory = sandbox.shotMediaDirectory
            .appendingPathComponent(".remote_tmp", isDirectory: true)
            .standardizedFileURL
        self.endpointProvider = endpointProvider
        self.onDownloadProgress = onDownloadProgress
    }

    // MARK: - ShotCameraSource Conformance

    func capabilities() async -> ShotCameraCapabilities {
        guard let endpoint = await endpointProvider() else {
            return ShotCameraCapabilities(
                sourceKind: .iphoneCompanion,
                captureMode: .clip,
                displayName: "Remote Camera",
                lenses: [],
                supportsLivePreview: false,
                supportsTorch: false,
                supportsFocusLock: false
            )
        }

        let sourceKind = Self.sourceKind(for: endpoint)
        let fallbackName = endpoint.deviceName ?? "\(endpoint.host):\(endpoint.port)"

        if let info = try? await client.fetchInfo(endpoint: endpoint) {
            let lensOptions = info.lenses.map { wire in
                ShotCameraLensOption(
                    wireId: wire,
                    displayName: wire.replacingOccurrences(of: "x", with: "×")
                )
            }
            return ShotCameraCapabilities(
                sourceKind: Self.sourceKind(kind: info.kind, mode: info.mode),
                captureMode: info.mode,
                displayName: info.deviceName.isEmpty ? fallbackName : info.deviceName,
                lenses: lensOptions,
                supportsLivePreview: false,
                supportsTorch: info.supportsTorch,
                supportsFocusLock: false,
                supportedResolutions: [.p720, .p1080],
                batteryPercent: info.batteryPercent
            )
        }

        return ShotCameraCapabilities(
            sourceKind: sourceKind,
            captureMode: endpoint.mode,
            displayName: fallbackName,
            lenses: [],
            supportsLivePreview: false,
            supportsTorch: endpoint.kind == .iphoneCompanion,
            supportsFocusLock: false
        )
    }

    func capturePreviewSnapshot(options: ShotCameraPreviewOptions) async throws -> Data {
        guard let endpoint = await endpointProvider() else {
            throw ShotCameraSourceError.endpointNotConfigured
        }
        do {
            return try await client.fetchSnapshot(endpoint: endpoint, options: options.toWireOptions())
        } catch ShotCameraClientError.companionInactive {
            throw ShotCameraSourceError.companionInactive
        } catch {
            throw ShotCameraSourceError.recordingFailed(Self.describeClientError(error))
        }
    }

    func startRecording(request: ShotCameraStartRequest) async throws -> ShotCameraStartAck {
        guard let endpoint = await endpointProvider() else {
            throw ShotCameraSourceError.endpointNotConfigured
        }

        let displayName = endpoint.deviceName ?? "\(endpoint.host):\(endpoint.port)"
        let sourceKind = Self.sourceKind(for: endpoint)

        if endpoint.mode == .snapshotBridge {
            // Best-effort `/start`: `ShotCameraClient` treats 404/501 as non-fatal no-op.
            let startResult = try? await client.startRecording(endpoint: endpoint, request: request)
            let clipId = startResult?.clipId ?? "bridge-\(request.shotId)"
            try ShotCameraScratchDirectory.prepareHardenedSubdirectory(at: workingDirectory)
            let outputURL = workingDirectory.appendingPathComponent("\(clipId).mp4")
            try? FileManager.default.removeItem(at: outputURL)

            let bridgeRecorder = SnapshotBridgeRecorder(
                client: client,
                endpoint: endpoint,
                shotStartedAtMs: request.shotStartedAtMs,
                maxDurationSeconds: request.maxDurationSeconds,
                snapshotOptions: ShotCameraSnapshotOptions(
                    lens: request.lens,
                    torch: request.torch,
                    maxWidth: request.resolution == .p1080 ? 1280 : 960
                ),
                outputURL: outputURL
            )
            await bridgeRecorder.start()

            activeSession = ActiveRemoteSession(
                clipId: clipId,
                shotId: request.shotId,
                shotStartedAtMs: request.shotStartedAtMs,
                endpoint: endpoint,
                sourceKind: .openCameraSnapshotBridge,
                sourceDisplayName: displayName,
                clockOffsetMs: 0,
                videoStartOffsetMs: 0,
                calibrationState: .calibrated,
                calibrationRttMs: startResult.map { Int($0.rttMs) },
                bridgeRecorder: bridgeRecorder
            )

            return ShotCameraStartAck(
                clipId: clipId,
                shotId: request.shotId,
                sourceKind: .openCameraSnapshotBridge,
                sourceDisplayName: displayName,
                videoStartOffsetMs: 0,
                calibrationState: .calibrated,
                calibrationRttMs: startResult.map { Int($0.rttMs) },
                remotePeerId: endpoint.serverId
            )
        }

        // Standard `clip` mode over Shot Camera v1.
        let startResult: ShotCameraCalibratedStartResult
        do {
            startResult = try await client.startRecording(endpoint: endpoint, request: request)
        } catch ShotCameraClientError.companionInactive {
            throw ShotCameraSourceError.companionInactive
        } catch {
            throw ShotCameraSourceError.recordingFailed(Self.describeClientError(error))
        }

        let calibrationState = startResult.calibrationState.mediaCalibrationState
        let rttInt = Int(startResult.rttMs)

        activeSession = ActiveRemoteSession(
            clipId: startResult.clipId,
            shotId: request.shotId,
            shotStartedAtMs: request.shotStartedAtMs,
            endpoint: endpoint,
            sourceKind: sourceKind,
            sourceDisplayName: displayName,
            clockOffsetMs: startResult.clockOffsetMs,
            videoStartOffsetMs: startResult.videoStartOffsetMs,
            calibrationState: calibrationState,
            calibrationRttMs: rttInt,
            bridgeRecorder: nil
        )

        return ShotCameraStartAck(
            clipId: startResult.clipId,
            shotId: request.shotId,
            sourceKind: sourceKind,
            sourceDisplayName: displayName,
            videoStartOffsetMs: startResult.videoStartOffsetMs,
            calibrationState: calibrationState,
            calibrationRttMs: rttInt,
            remotePeerId: endpoint.serverId
        )
    }

    func stopRecording(request: ShotCameraStopRequest) async throws -> ShotCameraCompletedClip {
        guard let session = activeSession else {
            throw ShotCameraSourceError.notRecording
        }
        activeSession = nil

        if let bridge = session.bridgeRecorder {
            return try await finalizeSnapshotBridge(session: session, bridge: bridge, tailMs: request.tailMs)
        }

        return try await finalizeRemoteClip(session: session, tailMs: request.tailMs)
    }

    func cancelRecording(clipId: String) async {
        guard let session = activeSession else { return }
        if !clipId.isEmpty && session.clipId != clipId {
            return
        }
        activeSession = nil

        if let bridge = session.bridgeRecorder {
            await bridge.cancel()
        }
        _ = try? await client.stopRecordingOnly(
            endpoint: session.endpoint,
            request: ShotCameraStopRequest(clipId: session.clipId, shotId: session.shotId, tailMs: 0)
        )
        _ = try? await client.deleteClip(endpoint: session.endpoint, clipId: session.clipId)
    }

    // MARK: - Pending Download Retry (For Interrupted Transfers / Companion Exit Recovery)

    func retryPendingDownload(
        forShotId shotId: String,
        clipId: String,
        endpoint: ShotCameraEndpoint,
        previousRecord: ShotMediaRecord?
    ) async throws -> ShotCameraCompletedClip {
        try ShotCameraScratchDirectory.prepareHardenedSubdirectory(at: workingDirectory)
        let destURL = workingDirectory.appendingPathComponent("retry-\(clipId)-\(UUID().uuidString.prefix(8)).mp4")
        try? FileManager.default.removeItem(at: destURL)

        let status = try? await client.fetchClipStatus(endpoint: endpoint, clipId: clipId)
        let downloaded = try await client.downloadClip(
            endpoint: endpoint,
            clipId: clipId,
            shotId: shotId,
            expectedSizeBytes: status.flatMap { $0.sizeBytes > 0 ? $0.sizeBytes : nil },
            expectedSha256: status.flatMap { $0.sha256.isEmpty ? nil : $0.sha256 },
            durationMs: status?.durationMs ?? previousRecord?.durationMs ?? 0,
            width: status?.width ?? previousRecord?.width ?? 0,
            height: status?.height ?? previousRecord?.height ?? 0,
            fps: status?.fps ?? previousRecord?.fps ?? 0,
            codec: status?.codec ?? "",
            recordingFirstFrameAtMs: status?.recordingFirstFrameAtMs,
            destinationURL: destURL,
            onProgress: onDownloadProgress
        )

        let sourceKind = previousRecord?.sourceKind ?? Self.sourceKind(for: endpoint)
        let displayName = previousRecord?.sourceDisplayName
            ?? endpoint.deviceName
            ?? "\(endpoint.host):\(endpoint.port)"

        return ShotCameraCompletedClip(
            clipId: clipId,
            shotId: shotId,
            sourceKind: sourceKind,
            sourceDisplayName: displayName,
            videoFileURL: downloaded.destinationURL,
            durationMs: downloaded.durationMs,
            videoStartOffsetMs: previousRecord?.videoStartOffsetMs ?? 0,
            firstFrameCapturedAtMs: downloaded.recordingFirstFrameAtMs,
            calibrationState: previousRecord?.calibrationState ?? .uncalibrated,
            calibrationRttMs: previousRecord?.calibrationRttMs,
            width: downloaded.width,
            height: downloaded.height,
            fps: downloaded.fps,
            sizeBytes: downloaded.sizeBytes,
            sha256: downloaded.sha256,
            transferState: .ready,
            remotePeerId: previousRecord?.remotePeerId ?? endpoint.serverId,
            remoteClipId: clipId,
            lastError: nil
        )
    }

    // MARK: - Private Finalization Paths

    private func finalizeRemoteClip(
        session: ActiveRemoteSession,
        tailMs: Int64
    ) async throws -> ShotCameraCompletedClip {
        try ShotCameraScratchDirectory.prepareHardenedSubdirectory(at: workingDirectory)
        let destURL = workingDirectory.appendingPathComponent("\(session.clipId).mp4")
        try? FileManager.default.removeItem(at: destURL)

        do {
            let downloaded = try await client.stopAndDownloadClip(
                endpoint: session.endpoint,
                clipId: session.clipId,
                shotId: session.shotId,
                tailMs: tailMs,
                destinationURL: destURL,
                onProgress: onDownloadProgress
            )
            let resolvedTiming = Self.reconcileFinalTiming(
                session: session,
                authoritativeFirstFrameAtMs: downloaded.recordingFirstFrameAtMs
            )
            return ShotCameraCompletedClip(
                clipId: session.clipId,
                shotId: session.shotId,
                sourceKind: session.sourceKind,
                sourceDisplayName: session.sourceDisplayName,
                videoFileURL: downloaded.destinationURL,
                durationMs: downloaded.durationMs,
                videoStartOffsetMs: resolvedTiming.videoStartOffsetMs,
                firstFrameCapturedAtMs: downloaded.recordingFirstFrameAtMs,
                calibrationState: resolvedTiming.calibrationState,
                calibrationRttMs: session.calibrationRttMs,
                width: downloaded.width,
                height: downloaded.height,
                fps: downloaded.fps,
                sizeBytes: downloaded.sizeBytes,
                sha256: downloaded.sha256,
                transferState: .ready,
                remotePeerId: session.endpoint.serverId,
                remoteClipId: session.clipId,
                lastError: nil
            )
        } catch ShotCameraClientError.companionInactive {
            // Review Focus #2: If the companion exited full-screen Companion mode mid-shot,
            // `ShotCameraServerHost` auto-finalized the clip into its spool and still permits
            // `GET /v1/camera/clip/{clipId}` while foregrounded. Attempt immediate pull!
            if let recovered = try? await retryPendingDownload(
                forShotId: session.shotId,
                clipId: session.clipId,
                endpoint: session.endpoint,
                previousRecord: nil
            ) {
                let resolvedTiming = Self.reconcileFinalTiming(
                    session: session,
                    authoritativeFirstFrameAtMs: recovered.firstFrameCapturedAtMs
                )
                return ShotCameraCompletedClip(
                    clipId: session.clipId,
                    shotId: session.shotId,
                    sourceKind: session.sourceKind,
                    sourceDisplayName: session.sourceDisplayName,
                    videoFileURL: recovered.videoFileURL,
                    durationMs: recovered.durationMs,
                    videoStartOffsetMs: resolvedTiming.videoStartOffsetMs,
                    firstFrameCapturedAtMs: recovered.firstFrameCapturedAtMs,
                    calibrationState: resolvedTiming.calibrationState,
                    calibrationRttMs: session.calibrationRttMs,
                    width: recovered.width,
                    height: recovered.height,
                    fps: recovered.fps,
                    sizeBytes: recovered.sizeBytes,
                    sha256: recovered.sha256,
                    transferState: .ready,
                    remotePeerId: session.endpoint.serverId,
                    remoteClipId: session.clipId,
                    lastError: nil
                )
            }
            return makePendingClip(
                session: session,
                errorMessage: Self.describeClientError(ShotCameraClientError.companionInactive("Companion exited"))
            )
        } catch {
            // Non-fatal transfer drop: persist `.pendingDownload` so user can one-tap retry later.
            return makePendingClip(session: session, errorMessage: Self.describeClientError(error))
        }
    }

    private func finalizeSnapshotBridge(
        session: ActiveRemoteSession,
        bridge: SnapshotBridgeRecorder,
        tailMs: Int64
    ) async throws -> ShotCameraCompletedClip {
        if tailMs > 0 {
            let clamped = min(tailMs, ShotCaptureSessionTracker.standardMaxTailMs)
            try? await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000)
        }

        // Best-effort `/stop` for firmware that toggles LEDs; 404/501/network errors are non-fatal.
        _ = try? await client.stopRecordingOnly(
            endpoint: session.endpoint,
            request: ShotCameraStopRequest(clipId: session.clipId, shotId: session.shotId, tailMs: 0)
        )

        let muxed = try await bridge.finish()
        let videoStartOffsetMs = muxed.firstFrameReceivedAtMs - session.shotStartedAtMs

        return ShotCameraCompletedClip(
            clipId: session.clipId,
            shotId: session.shotId,
            sourceKind: .openCameraSnapshotBridge,
            sourceDisplayName: session.sourceDisplayName,
            videoFileURL: muxed.outputURL,
            durationMs: muxed.durationMs,
            videoStartOffsetMs: videoStartOffsetMs,
            calibrationState: .calibrated,
            calibrationRttMs: session.calibrationRttMs,
            width: muxed.width,
            height: muxed.height,
            fps: muxed.fps,
            sizeBytes: muxed.sizeBytes,
            sha256: muxed.sha256,
            transferState: .ready,
            remotePeerId: session.endpoint.serverId,
            remoteClipId: nil,
            lastError: nil
        )
    }

    private func makePendingClip(
        session: ActiveRemoteSession,
        errorMessage: String
    ) -> ShotCameraCompletedClip {
        ShotCameraCompletedClip(
            clipId: session.clipId,
            shotId: session.shotId,
            sourceKind: session.sourceKind,
            sourceDisplayName: session.sourceDisplayName,
            videoFileURL: nil,
            durationMs: 0,
            videoStartOffsetMs: session.videoStartOffsetMs,
            calibrationState: session.calibrationState,
            calibrationRttMs: session.calibrationRttMs,
            width: 0,
            height: 0,
            fps: 0,
            sizeBytes: 0,
            sha256: "",
            transferState: .pendingDownload,
            remotePeerId: session.endpoint.serverId,
            remoteClipId: session.clipId,
            lastError: errorMessage
        )
    }

    private static func reconcileFinalTiming(
        session: ActiveRemoteSession,
        authoritativeFirstFrameAtMs: Int64?
    ) -> (videoStartOffsetMs: Int64, calibrationState: ShotMediaCalibrationState) {
        guard let firstFrameAtMs = authoritativeFirstFrameAtMs else {
            return (session.videoStartOffsetMs, session.calibrationState)
        }
        let rtt = Int64(session.calibrationRttMs ?? Int(ShotCameraProtocol.calibratedMaxRttMs + 1))
        let recalibrated = ShotCameraTimeCalibration.computeOffsetWithKnownClock(
            clockOffsetMs: session.clockOffsetMs,
            rttMs: rtt,
            recordingFirstFrameAtMs: firstFrameAtMs,
            shotStartedAtMs: session.shotStartedAtMs
        )
        return (recalibrated.videoStartOffsetMs, recalibrated.calibrationState.mediaCalibrationState)
    }

    private static func sourceKind(for endpoint: ShotCameraEndpoint) -> ShotCameraSourceKind {
        sourceKind(kind: endpoint.kind, mode: endpoint.mode)
    }

    private static func sourceKind(
        kind: ShotCameraDeviceKind,
        mode: ShotCameraCaptureMode
    ) -> ShotCameraSourceKind {
        if mode == .snapshotBridge {
            return .openCameraSnapshotBridge
        }
        return kind == .iphoneCompanion ? .iphoneCompanion : .openCamera
    }

    private static func describeClientError(_ error: Error) -> String {
        if let err = error as? ShotCameraClientError {
            switch err {
            case .disallowedHost(let h): return "Disallowed host: \(h)"
            case .invalidPort(let p): return "Invalid port: \(p)"
            case .unreachable(let m): return m.isEmpty ? "Remote camera unreachable" : m
            case .unauthorized(let m): return m.isEmpty ? "Unauthorized camera peer" : m
            case .clockSkew(let m): return m.isEmpty ? "Clock skew exceeds window" : m
            case .replayNonce(let m): return m.isEmpty ? "Replay nonce rejected" : m
            case .companionInactive: return "Companion camera screen is inactive"
            case .busyRecording: return "Remote camera is already recording"
            case .rateLimited(let s): return "Pairing rate limited (\(s)s)"
            case .pairRejected(let m): return m
            case .pairExpired: return "Pairing session expired"
            case .notFound(let m): return m.isEmpty ? "Remote clip not found" : m
            case .finalizingTimeout: return "Remote clip finalization timed out"
            case .clipFailed(let m): return m
            case .payloadTooLarge(let n): return "Snapshot exceeded size limit (\(n) bytes)"
            case .checksumMismatch: return "Downloaded clip SHA-256 verification failed"
            case .invalidResponse(let m): return m
            case .protocolError(let code, let errCode, let msg):
                return msg.isEmpty ? "HTTP \(code) (\(errCode))" : msg
            }
        }
        return error.localizedDescription
    }
}

// MARK: - Snapshot Bridge Local MP4 Muxer (~3 fps HTTP JPEG Polling -> Calibrated H.264 MP4)

private actor SnapshotBridgeRecorder {
    struct MuxedResult: Sendable {
        let outputURL: URL
        let firstFrameReceivedAtMs: Int64
        let durationMs: Int64
        let width: Int
        let height: Int
        let fps: Double
        let sizeBytes: Int64
        let sha256: String
    }

    private let client: ShotCameraClient
    private let endpoint: ShotCameraEndpoint
    private let shotStartedAtMs: Int64
    private let maxDurationSeconds: Int
    private let snapshotOptions: ShotCameraSnapshotOptions
    private let outputURL: URL

    private var pollingTask: Task<Void, Never>?
    private var stopRequested = false

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var width: Int = 0
    private var height: Int = 0
    private var firstFrameReceivedAtMs: Int64?
    private var lastFrameReceivedAtMs: Int64?
    private var lastAppendedRelMs: Int64 = -1
    private var frameCount: Int = 0

    init(
        client: ShotCameraClient,
        endpoint: ShotCameraEndpoint,
        shotStartedAtMs: Int64,
        maxDurationSeconds: Int,
        snapshotOptions: ShotCameraSnapshotOptions,
        outputURL: URL
    ) {
        self.client = client
        self.endpoint = endpoint
        self.shotStartedAtMs = shotStartedAtMs
        self.maxDurationSeconds = max(5, min(ShotCameraProtocol.maxAllowedDurationSeconds, maxDurationSeconds))
        self.snapshotOptions = snapshotOptions
        self.outputURL = outputURL
    }

    func start() {
        stopRequested = false
        let deadline = Date().addingTimeInterval(TimeInterval(maxDurationSeconds))
        pollingTask = Task { [weak self] in
            while !Task.isCancelled && Date() < deadline {
                guard let self else { break }
                if await self.isStopRequested() { break }
                let loopStart = Date()
                if let frame = try? await self.client.pollSnapshotFrame(
                    endpoint: self.endpoint,
                    options: self.snapshotOptions
                ) {
                    await self.appendJPEG(frame.jpegData, receivedAtMs: frame.receivedAtMs)
                }
                let elapsedNs = UInt64(max(0, Date().timeIntervalSince(loopStart)) * 1_000_000_000)
                let targetInterval: UInt64 = 333_000_000 // ~3 fps
                if elapsedNs < targetInterval {
                    try? await Task.sleep(nanoseconds: targetInterval - elapsedNs)
                }
            }
        }
    }

    func cancel() async {
        stopRequested = true
        pollingTask?.cancel()
        pollingTask = nil
        writer?.cancelWriting()
        writer = nil
        input = nil
        adaptor = nil
        try? FileManager.default.removeItem(at: outputURL)
    }

    func finish() async throws -> MuxedResult {
        stopRequested = true
        pollingTask?.cancel()
        if let task = pollingTask {
            _ = await task.value
        }
        pollingTask = nil

        guard let writer, let input, frameCount > 0, let firstMs = firstFrameReceivedAtMs else {
            try? FileManager.default.removeItem(at: outputURL)
            throw ShotCameraSourceError.recordingFailed("Snapshot bridge received no frames.")
        }

        if writer.status == .writing {
            input.markAsFinished()
            await writer.finishWriting()
        }

        guard writer.status == .completed else {
            let detail = writer.error?.localizedDescription ?? "AVAssetWriter failed to finalize snapshot bridge clip."
            try? FileManager.default.removeItem(at: outputURL)
            throw ShotCameraSourceError.recordingFailed(detail)
        }

        let lastMs = lastFrameReceivedAtMs ?? firstMs
        let durationMs = max(333, lastMs - firstMs + 333)
        let fps = max(1.0, min(15.0, Double(frameCount) / (Double(durationMs) / 1000.0)))
        let (sizeBytes, sha256) = try Self.fileSizeAndSHA256(at: outputURL)

        return MuxedResult(
            outputURL: outputURL,
            firstFrameReceivedAtMs: firstMs,
            durationMs: durationMs,
            width: width,
            height: height,
            fps: fps,
            sizeBytes: sizeBytes,
            sha256: sha256
        )
    }

    private func isStopRequested() -> Bool {
        stopRequested
    }

    private func appendJPEG(_ jpegData: Data, receivedAtMs: Int64) async {
        guard !stopRequested else { return }
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return
        }

        let imgW = max(2, (cgImage.width / 2) * 2)
        let imgH = max(2, (cgImage.height / 2) * 2)

        if writer == nil {
            do {
                let newWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
                newWriter.shouldOptimizeForNetworkUse = true
                let settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: imgW,
                    AVVideoHeightKey: imgH,
                ]
                let newInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
                newInput.expectsMediaDataInRealTime = true
                let pixelAttrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferWidthKey as String: imgW,
                    kCVPixelBufferHeightKey as String: imgH,
                    kCVPixelBufferCGImageCompatibilityKey as String: true,
                    kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
                ]
                let newAdaptor = AVAssetWriterInputPixelBufferAdaptor(
                    assetWriterInput: newInput,
                    sourcePixelBufferAttributes: pixelAttrs
                )
                guard newWriter.canAdd(newInput) else { return }
                newWriter.add(newInput)
                guard newWriter.startWriting() else { return }
                newWriter.startSession(atSourceTime: .zero)
                writer = newWriter
                input = newInput
                adaptor = newAdaptor
                width = imgW
                height = imgH
                firstFrameReceivedAtMs = receivedAtMs
            } catch {
                return
            }
        }

        guard let writer, let input, let adaptor,
              writer.status == .writing,
              let firstMs = firstFrameReceivedAtMs else {
            return
        }

        var waitAttempts = 0
        while !input.isReadyForMoreMediaData && waitAttempts < 20 {
            try? await Task.sleep(nanoseconds: 5_000_000)
            waitAttempts += 1
        }
        guard input.isReadyForMoreMediaData else { return }

        guard let pixelBuffer = Self.makePixelBuffer(
            from: cgImage,
            width: width,
            height: height,
            pool: adaptor.pixelBufferPool
        ) else {
            return
        }

        let rawRelMs = max(0, receivedAtMs - firstMs)
        let relMs = max(rawRelMs, lastAppendedRelMs + 1)
        let pts = CMTime(value: CMTimeValue(relMs), timescale: 1_000)
        if adaptor.append(pixelBuffer, withPresentationTime: pts) {
            lastAppendedRelMs = relMs
            lastFrameReceivedAtMs = receivedAtMs
            frameCount += 1
        }
    }

    private static func makePixelBuffer(
        from image: CGImage,
        width: Int,
        height: Int,
        pool: CVPixelBufferPool?
    ) -> CVPixelBuffer? {
        var pixelBufferOut: CVPixelBuffer?
        let status: CVReturn
        if let pool {
            status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
        } else {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
            status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                attrs as CFDictionary,
                &pixelBufferOut
            )
        }
        guard status == kCVReturnSuccess, let buffer = pixelBufferOut else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let baseAddr = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: baseAddr,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private static func fileSizeAndSHA256(at url: URL) throws -> (Int64, String) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try handle.read(upToCount: 65_536), !chunk.isEmpty {
            hasher.update(data: chunk)
            total += Int64(chunk.count)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (total, digest)
    }
}
