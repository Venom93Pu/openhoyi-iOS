@preconcurrency import AVFoundation
import CoreGraphics
import CoreMedia
import CoreText
import CoreVideo
import CryptoKit
import Foundation
import HoyiData
import HoyiNetwork
import ImageIO
import UniformTypeIdentifiers

// MARK: - Mock Synthetic Shot Camera Source (Strictly `.mock` Runtime Mode)

/// Zero-permission, zero-LAN synthetic camera driver used exclusively in `.mock` runtime mode.
/// Synthesizes a valid playable H.264 MP4 depicting an animated bottomless portafilter extraction
/// with crisp elapsed-time overlays so Simulator UI tests and offline demos exercise the full
/// `ShotMediaStore` -> `AVPlayer` -> `ShotVideoContactSheetRenderer` pipeline deterministically.
actor MockShotCameraSource: ShotCameraSource {
    private struct ActiveMockSession {
        let clipId: String
        let shotId: String
        let startedAtMs: Int64
        let resolution: ShotCameraResolutionPreset
        let lens: String
        let torch: ShotCameraTorchLevel
    }

    private let scratchDirectory: URL
    private var activeSession: ActiveMockSession?
    private var selectedLensId: String = "1x"
    private var torchLevel: ShotCameraTorchLevel = .off
    private var focusLocked: Bool = false
    private var focusPoint: CGPoint?

    static let mockLenses: [ShotCameraLensOption] = [
        ShotCameraLensOption(wireId: "0.5x", displayName: "0.5×"),
        ShotCameraLensOption(wireId: "1x", displayName: "1×"),
        ShotCameraLensOption(wireId: "2x", displayName: "2×"),
    ]

    init(sandbox: StorageSandbox) {
        self.scratchDirectory = sandbox.rootDirectory
            .appendingPathComponent("shot_camera_mock_tmp", isDirectory: true)
            .standardizedFileURL
    }

    // MARK: - ShotCameraSource Conformance

    func capabilities() async -> ShotCameraCapabilities {
        ShotCameraCapabilities(
            sourceKind: .mock,
            captureMode: .clip,
            displayName: "Mock Bottomless Camera",
            lenses: Self.mockLenses,
            supportsLivePreview: true,
            supportsTorch: true,
            supportsFocusLock: true,
            supportedResolutions: [.p720, .p1080],
            batteryPercent: 86
        )
    }

    func capturePreviewSnapshot(options: ShotCameraPreviewOptions) async throws -> Data {
        let lens = options.lens ?? selectedLensId
        let torch = options.torch ?? torchLevel
        let targetWidth = max(320, min(960, options.maxWidth ?? 640))
        let targetHeight = (targetWidth * 9 / 16 / 2) * 2
        guard let data = Self.renderSyntheticJPEG(
            width: targetWidth,
            height: targetHeight,
            progress: 0.48,
            elapsedSeconds: 14.2,
            lensLabel: lens.replacingOccurrences(of: "x", with: "×"),
            torch: torch
        ) else {
            throw ShotCameraSourceError.recordingFailed("Failed to synthesize mock preview JPEG.")
        }
        return data
    }

    func startRecording(request: ShotCameraStartRequest) async throws -> ShotCameraStartAck {
        let clipId = "mock-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(14).lowercased())"
        let lens = request.lens ?? selectedLensId
        let torch = request.torch ?? torchLevel
        activeSession = ActiveMockSession(
            clipId: clipId,
            shotId: request.shotId,
            startedAtMs: request.shotStartedAtMs,
            resolution: request.resolution,
            lens: lens,
            torch: torch
        )
        return ShotCameraStartAck(
            clipId: clipId,
            shotId: request.shotId,
            sourceKind: .mock,
            sourceDisplayName: "Mock Bottomless Camera",
            videoStartOffsetMs: 0,
            calibrationState: .calibrated,
            calibrationRttMs: 0,
            remotePeerId: nil
        )
    }

    func stopRecording(request: ShotCameraStopRequest) async throws -> ShotCameraCompletedClip {
        guard let session = activeSession else {
            throw ShotCameraSourceError.notRecording
        }
        activeSession = nil

        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let rawElapsed = max(0, nowMs - session.startedAtMs) + max(0, request.tailMs)
        let durationMs = min(max(rawElapsed, 3_000), 45_000)

        try FileManager.default.createDirectory(at: scratchDirectory, withIntermediateDirectories: true)
        let outputURL = scratchDirectory.appendingPathComponent("\(session.clipId).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let width = 320
        let height = 240
        let fps: Int32 = 6
        try await Self.synthesizeBottomlessMP4(
            at: outputURL,
            width: width,
            height: height,
            fps: fps,
            durationMs: durationMs,
            lensLabel: session.lens.replacingOccurrences(of: "x", with: "×"),
            torch: session.torch
        )

        let (sizeBytes, sha256) = try Self.fileSizeAndSHA256(at: outputURL)
        return ShotCameraCompletedClip(
            clipId: session.clipId,
            shotId: session.shotId,
            sourceKind: .mock,
            sourceDisplayName: "Mock Bottomless Camera",
            videoFileURL: outputURL,
            durationMs: durationMs,
            videoStartOffsetMs: 0,
            calibrationState: .calibrated,
            calibrationRttMs: 0,
            width: width,
            height: height,
            fps: Double(fps),
            sizeBytes: sizeBytes,
            sha256: sha256,
            transferState: .ready,
            remotePeerId: nil,
            remoteClipId: nil,
            lastError: nil
        )
    }

    func cancelRecording(clipId: String) async {
        if let active = activeSession, clipId.isEmpty || active.clipId == clipId {
            activeSession = nil
        }
    }

    // MARK: - Framing Controls (Mock)

    func currentFramingState() -> ShotCameraFramingState {
        ShotCameraFramingState(
            selectedLensId: selectedLensId,
            torchLevel: torchLevel,
            isFocusAndExposureLocked: focusLocked,
            focusPoint: focusPoint,
            availableLenses: Self.mockLenses,
            supportsTorch: true,
            supportsFocusLock: true,
            activeSourceKind: .mock
        )
    }

    func selectLens(_ wireId: String) -> ShotCameraFramingState {
        if Self.mockLenses.contains(where: { $0.wireId == wireId }) {
            selectedLensId = wireId
        }
        return currentFramingState()
    }

    func focusAndExpose(at point: CGPoint, lock: Bool) -> ShotCameraFramingState {
        focusPoint = CGPoint(x: min(1, max(0, point.x)), y: min(1, max(0, point.y)))
        focusLocked = lock
        return currentFramingState()
    }

    func setFocusAndExposureLocked(_ locked: Bool) -> ShotCameraFramingState {
        focusLocked = locked
        return currentFramingState()
    }

    func setTorchLevel(_ level: ShotCameraTorchLevel) -> ShotCameraFramingState {
        torchLevel = level
        return currentFramingState()
    }

    // MARK: - Synthetic Frame & MP4 Rendering

    static func synthesizeBottomlessMP4(
        at url: URL,
        width: Int = 320,
        height: Int = 240,
        fps: Int32 = 6,
        durationMs: Int64,
        lensLabel: String = "1×",
        torch: ShotCameraTorchLevel = .off
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = false

        let pixelBufferAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: pixelBufferAttrs
        )

        guard writer.canAdd(input) else {
            throw ShotCameraSourceError.recordingFailed("Cannot attach synthetic video writer input.")
        }
        writer.add(input)
        guard writer.startWriting() else {
            throw ShotCameraSourceError.recordingFailed(writer.error?.localizedDescription ?? "Writer start failed.")
        }
        writer.startSession(atSourceTime: .zero)

        let durationSeconds = max(1.0, Double(durationMs) / 1000.0)
        let totalFrames = max(6, Int((durationSeconds * Double(fps)).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

        for frameIndex in 0..<totalFrames {
            var retries = 0
            while !input.isReadyForMoreMediaData && retries < 200 {
                try await Task.sleep(nanoseconds: 2_000_000)
                retries += 1
            }
            var pixelBufferOut: CVPixelBuffer?
            let status: CVReturn
            if let pool = adaptor.pixelBufferPool {
                status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pixelBufferOut)
            } else {
                status = CVPixelBufferCreate(
                    kCFAllocatorDefault,
                    width,
                    height,
                    kCVPixelFormatType_32BGRA,
                    pixelBufferAttrs as CFDictionary,
                    &pixelBufferOut
                )
            }
            guard status == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
                throw ShotCameraSourceError.recordingFailed("Failed to allocate synthetic pixel buffer.")
            }

            CVPixelBufferLockBaseAddress(pixelBuffer, [])
            if let baseAddr = CVPixelBufferGetBaseAddress(pixelBuffer) {
                let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
                let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                if let ctx = CGContext(
                    data: baseAddr,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: bitmapInfo
                ) {
                    let progress = CGFloat(frameIndex) / CGFloat(max(1, totalFrames - 1))
                    let elapsedSec = Double(frameIndex) / Double(fps)
                    drawBottomlessFrame(
                        in: ctx,
                        width: CGFloat(width),
                        height: CGFloat(height),
                        progress: progress,
                        elapsedSeconds: elapsedSec,
                        lensLabel: lensLabel,
                        torch: torch
                    )
                }
            }
            CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

            let pts = CMTime(value: CMTimeValue(frameIndex), timescale: fps)
            _ = adaptor.append(pixelBuffer, withPresentationTime: pts)
        }

        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ShotCameraSourceError.recordingFailed(writer.error?.localizedDescription ?? "Mock MP4 finish failed.")
        }
    }

    static func renderSyntheticJPEG(
        width: Int,
        height: Int,
        progress: CGFloat,
        elapsedSeconds: Double,
        lensLabel: String,
        torch: ShotCameraTorchLevel
    ) -> Data? {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        drawBottomlessFrame(
            in: ctx,
            width: CGFloat(width),
            height: CGFloat(height),
            progress: progress,
            elapsedSeconds: elapsedSeconds,
            lensLabel: lensLabel,
            torch: torch
        )

        guard let cgImage = ctx.makeImage() else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            out as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    private static func drawBottomlessFrame(
        in ctx: CGContext,
        width: CGFloat,
        height: CGFloat,
        progress: CGFloat,
        elapsedSeconds: Double,
        lensLabel: String,
        torch: ShotCameraTorchLevel
    ) {
        let torchBoost: CGFloat = switch torch {
        case .off: 0.0
        case .low: 0.06
        case .medium: 0.12
        case .high: 0.18
        }

        // Dark stainless backdrop
        ctx.setFillColor(red: 0.09 + torchBoost, green: 0.08 + torchBoost, blue: 0.08 + torchBoost, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let cx = width * 0.5
        let cy = height * 0.5
        let basketRadius = min(width, height) * 0.36

        // Metallic portafilter outer ring
        ctx.setFillColor(red: 0.32 + torchBoost, green: 0.33 + torchBoost, blue: 0.35 + torchBoost, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(
            x: cx - basketRadius * 1.12,
            y: cy - basketRadius * 1.12,
            width: basketRadius * 2.24,
            height: basketRadius * 2.24
        ))

        // Inner filter basket base
        ctx.setFillColor(red: 0.16 + torchBoost * 0.5, green: 0.11 + torchBoost * 0.4, blue: 0.08 + torchBoost * 0.3, alpha: 1.0)
        ctx.fillEllipse(in: CGRect(
            x: cx - basketRadius,
            y: cy - basketRadius,
            width: basketRadius * 2,
            height: basketRadius * 2
        ))

        // Phase 1: Wetting beads (0.05..0.35)
        if progress >= 0.05 {
            let wetAlpha = min(1.0, (progress - 0.05) / 0.25)
            ctx.setFillColor(red: 0.42 + torchBoost, green: 0.22 + torchBoost * 0.6, blue: 0.08, alpha: wetAlpha)
            for idx in 0..<8 {
                let angle = CGFloat(idx) * (.pi / 4.0) + progress * 0.3
                let ringR = basketRadius * (0.62 - min(0.32, progress * 0.45))
                let bx = cx + cos(angle) * ringR
                let by = cy + sin(angle) * ringR
                let beadR = basketRadius * (0.12 + min(0.10, progress * 0.15))
                ctx.fillEllipse(in: CGRect(x: bx - beadR, y: by - beadR, width: beadR * 2, height: beadR * 2))
            }
        }

        // Phase 2 & 3: Confluence & tiger-striped crema transitioning into blonding
        if progress >= 0.20 {
            let coneFactor = min(1.0, (progress - 0.20) / 0.45)
            let blonding = max(0.0, (progress - 0.72) / 0.28)
            let streamR = basketRadius * (0.20 + 0.34 * coneFactor)
            let red = min(1.0, 0.68 + 0.24 * blonding + torchBoost)
            let green = min(1.0, 0.36 + 0.38 * blonding + torchBoost)
            let blue = min(1.0, 0.12 + 0.26 * blonding + torchBoost * 0.5)
            ctx.setFillColor(red: red, green: green, blue: blue, alpha: 0.95)
            ctx.fillEllipse(in: CGRect(x: cx - streamR, y: cy - streamR, width: streamR * 2, height: streamR * 2))

            // Dark tiger stripe inner core
            let coreR = streamR * (0.45 - 0.15 * blonding)
            ctx.setFillColor(red: 0.28 + 0.20 * blonding, green: 0.14 + 0.16 * blonding, blue: 0.05 + 0.08 * blonding, alpha: 0.9)
            ctx.fillEllipse(in: CGRect(x: cx - coreR, y: cy - coreR, width: coreR * 2, height: coreR * 2))
        }

        // Crisp timestamp overlay bar (top-left, CoreGraphics Y-up coordinates)
        let label = String(format: "MOCK %@  T+%04.1fs", lensLabel, elapsedSeconds)
        let barHeight: CGFloat = max(20, height * 0.11)
        ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 0.58)
        ctx.fill(CGRect(x: 8, y: height - barHeight - 8, width: min(width - 16, barHeight * 8.2), height: barHeight))

        let fontSize = max(10, barHeight * 0.55)
        let font = CTFontCreateWithName("Menlo-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 1, green: 0.92, blue: 0.72, alpha: 1),
        ]
        if let attrStr = CFAttributedStringCreate(nil, label as CFString, attrs as CFDictionary) {
            let line = CTLineCreateWithAttributedString(attrStr)
            ctx.textPosition = CGPoint(x: 14, y: height - barHeight - 8 + (barHeight - fontSize) * 0.35)
            CTLineDraw(line, ctx)
        }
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

// MARK: - Mock Shot Camera Server Delegate (For Offline Companion UI Testing)

actor MockShotCameraServerDelegate: ShotCameraServerDelegate {
    private struct SpooledMockClip: Sendable {
        let clipId: String
        let shotId: String
        let fileURL: URL
        let durationMs: Int64
        let sizeBytes: Int64
        let sha256: String
        let width: Int
        let height: Int
        let fps: Double
        let createdAtMs: Int64
    }

    private let mockSource: MockShotCameraSource
    private let spoolDirectory: URL
    private let onRecordingStateChanged: (@Sendable (Bool, String?) async -> Void)?

    private var activeClipId: String?
    private var activeShotId: String?
    private var spooledClips: [String: SpooledMockClip] = [:]
    private var spooledOrder: [String] = []

    init(
        mockSource: MockShotCameraSource,
        sandbox: StorageSandbox,
        onRecordingStateChanged: (@Sendable (Bool, String?) async -> Void)? = nil
    ) {
        self.mockSource = mockSource
        self.spoolDirectory = sandbox.rootDirectory
            .appendingPathComponent("shot_camera_mock_spool", isDirectory: true)
            .standardizedFileURL
        self.onRecordingStateChanged = onRecordingStateChanged
    }

    func currentCapabilities() async -> ShotCameraServerCapabilities {
        let caps = await mockSource.capabilities()
        return ShotCameraServerCapabilities(
            kind: .iphoneCompanion,
            mode: .clip,
            lenses: caps.lenses.map(\.wireId),
            supportsTorch: caps.supportsTorch,
            batteryPercent: caps.batteryPercent
        )
    }

    func captureSnapshot(options: ShotCameraSnapshotOptions) async throws -> Data {
        do {
            return try await mockSource.capturePreviewSnapshot(options: ShotCameraPreviewOptions(
                lens: options.lens,
                torch: options.torch,
                maxWidth: options.maxWidth ?? 640
            ))
        } catch {
            throw ShotCameraServerDelegateError.captureFailed(error.localizedDescription)
        }
    }

    func startLocalClip(request: ShotCameraStartRequest) async throws -> ShotCameraStartResponse {
        if let existing = activeClipId {
            throw ShotCameraServerDelegateError.busyRecording("Already recording \(existing)")
        }
        let receivedAt = Self.wallNowMs()
        do {
            let ack = try await mockSource.startRecording(request: request)
            activeClipId = ack.clipId
            activeShotId = request.shotId
            let repliedAt = max(receivedAt, Self.wallNowMs())
            await onRecordingStateChanged?(true, request.shotId)
            return ShotCameraStartResponse(
                clipId: ack.clipId,
                shotId: request.shotId,
                serverReceivedAtMs: receivedAt,
                recordingFirstFrameAtMs: receivedAt,
                serverRepliedAtMs: repliedAt
            )
        } catch {
            throw ShotCameraServerDelegateError.captureFailed(error.localizedDescription)
        }
    }

    func stopLocalClip(request: ShotCameraStopRequest) async throws -> ShotCameraStopResponse {
        do {
            let completed = try await mockSource.stopRecording(request: request)
            activeClipId = nil
            activeShotId = nil
            await onRecordingStateChanged?(false, nil)
            guard let url = completed.videoFileURL else {
                throw ShotCameraServerDelegateError.captureFailed("Mock video URL missing")
            }
            try FileManager.default.createDirectory(at: spoolDirectory, withIntermediateDirectories: true)
            let dest = spoolDirectory.appendingPathComponent("\(completed.clipId).mp4")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: url, to: dest)

            let rec = SpooledMockClip(
                clipId: completed.clipId,
                shotId: completed.shotId,
                fileURL: dest,
                durationMs: completed.durationMs,
                sizeBytes: completed.sizeBytes,
                sha256: completed.sha256,
                width: completed.width,
                height: completed.height,
                fps: completed.fps,
                createdAtMs: Self.wallNowMs()
            )
            spooledClips[rec.clipId] = rec
            spooledOrder.removeAll { $0 == rec.clipId }
            spooledOrder.append(rec.clipId)
            pruneSpoolLocked()

            return ShotCameraStopResponse(
                clipId: rec.clipId,
                status: .ready,
                durationMs: rec.durationMs,
                sizeBytes: rec.sizeBytes,
                sha256: rec.sha256,
                width: rec.width,
                height: rec.height,
                fps: rec.fps,
                codec: "h264"
            )
        } catch let err as ShotCameraServerDelegateError {
            activeClipId = nil
            activeShotId = nil
            await onRecordingStateChanged?(false, nil)
            throw err
        } catch {
            activeClipId = nil
            activeShotId = nil
            await onRecordingStateChanged?(false, nil)
            throw ShotCameraServerDelegateError.captureFailed(error.localizedDescription)
        }
    }

    func clipStatus(clipId: String) async -> ShotCameraClipStatusResponse? {
        pruneSpoolLocked()
        guard let rec = spooledClips[clipId] else { return nil }
        return ShotCameraClipStatusResponse(
            clipId: rec.clipId,
            shotId: rec.shotId,
            status: .ready,
            durationMs: rec.durationMs,
            sizeBytes: rec.sizeBytes,
            sha256: rec.sha256,
            width: rec.width,
            height: rec.height,
            fps: rec.fps,
            codec: "h264"
        )
    }

    func readClipRange(clipId: String, offset: Int64, length: Int) async throws -> ShotCameraClipSlice {
        pruneSpoolLocked()
        guard let rec = spooledClips[clipId] else {
            throw ShotCameraServerDelegateError.notFound(clipId)
        }
        guard offset >= 0, offset < rec.sizeBytes else {
            throw ShotCameraServerDelegateError.rangeNotSatisfiable(totalBytes: rec.sizeBytes)
        }
        let capped = min(
            max(1, length),
            ShotCameraProtocol.maxServerRangeSliceBytes,
            Int(min(Int64(Int.max), rec.sizeBytes - offset))
        )
        let handle = try FileHandle(forReadingFrom: rec.fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: capped) ?? Data()
        return ShotCameraClipSlice(data: data, totalBytes: rec.sizeBytes, sha256: rec.sha256)
    }

    func deleteClip(clipId: String) async throws -> Bool {
        guard let removed = spooledClips.removeValue(forKey: clipId) else { return false }
        spooledOrder.removeAll { $0 == clipId }
        try? FileManager.default.removeItem(at: removed.fileURL)
        return true
    }

    func clearSpoolForSandboxOrRestore() async {
        if let active = activeClipId {
            await mockSource.cancelRecording(clipId: active)
            activeClipId = nil
            activeShotId = nil
            await onRecordingStateChanged?(false, nil)
        }
        for rec in spooledClips.values {
            try? FileManager.default.removeItem(at: rec.fileURL)
        }
        spooledClips.removeAll()
        spooledOrder.removeAll()
        try? FileManager.default.removeItem(at: spoolDirectory)
    }

    private func pruneSpoolLocked() {
        let now = Self.wallNowMs()
        for id in spooledClips.values.filter({ now - $0.createdAtMs > ShotCameraProtocol.spoolTTLMs }).map(\.clipId) {
            if let rec = spooledClips.removeValue(forKey: id) {
                try? FileManager.default.removeItem(at: rec.fileURL)
            }
            spooledOrder.removeAll { $0 == id }
        }
        while spooledOrder.count > ShotCameraProtocol.maxSpoolClips {
            let oldest = spooledOrder.removeFirst()
            if let rec = spooledClips.removeValue(forKey: oldest) {
                try? FileManager.default.removeItem(at: rec.fileURL)
            }
        }
    }

    private static func wallNowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }
}
