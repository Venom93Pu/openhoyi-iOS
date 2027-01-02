@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import CryptoKit
import Foundation
import HoyiData
import HoyiNetwork
import ImageIO
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Local AVFoundation Camera Driver (iPhone / iPad / iPadOS 17+ USB-C UVC)

/// Silent video-only `AVCaptureSession` + `AVAssetWriter` driver supporting:
/// - Built-in wide / ultra-wide / telephoto / front cameras + iPadOS 17+ `.external` USB-C UVC cameras
/// - HEVC preferred with automatic H.264 fallback (`720p` / `1080p` @ 30fps), strictly ZERO audio track
/// - Lens switching, tap-to-focus & AE/AF lock, low/medium/high torch illumination
/// - Shared live `AVCaptureSession` accessor for SwiftUI `AVCaptureVideoPreviewLayer`
final class LocalAVShotCameraSource: NSObject, ShotCameraSource, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private static let hevcBitrate720p = 2_800_000
    private static let h264Bitrate720p = 4_000_000
    private static let hevcBitrate1080p = 5_200_000
    private static let h264Bitrate1080p = 7_500_000

    /// Exposed nonisolated for SwiftUI `AVCaptureVideoPreviewLayer` viewfinder attachment.
    nonisolated let captureSession = AVCaptureSession()

    private let scratchDirectory: URL
    private let sessionQueue = DispatchQueue(label: "io.openhoyi.camera.local-av.session", qos: .userInitiated)
    private let sampleQueue = DispatchQueue(label: "io.openhoyi.camera.local-av.sample", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    // Protected strictly by `stateLock` for fast cross-queue sample access.
    private let stateLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var activeWriter: ActiveWriterState?
    private var firstFrameWaiters: [String: [CheckedContinuation<Int64?, Never>]] = [:]
    private var rotationPolicy = ShotCameraRotationLockPolicy()

    /// `@MainActor` bridge owning iOS 17+ `AVCaptureDevice.RotationCoordinator` KVO observers so
    /// preview layers and video capture outputs track true physical horizon-level orientation
    /// (even when iOS Portrait Orientation Lock is enabled).
    @MainActor
    private final class RotationCoordinatorBox {
        private var coordinator: AVCaptureDevice.RotationCoordinator?
        private var previewObservation: NSKeyValueObservation?
        private var captureObservation: NSKeyValueObservation?
        private weak var previewLayer: AVCaptureVideoPreviewLayer?
        private var device: AVCaptureDevice?
        var onCaptureAngleChanged: ((Double) -> Void)?

        func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
            previewLayer = layer
            rebuild()
        }

        func detachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
            guard previewLayer === layer else { return }
            previewLayer = nil
            rebuild()
        }

        func updateDevice(_ newDevice: AVCaptureDevice?) {
            device = newDevice
            rebuild()
        }

        func currentHorizonCaptureAngle() -> Double? {
            if let coordinator {
                return Double(coordinator.videoRotationAngleForHorizonLevelCapture)
            }
            guard let device else { return nil }
            let isUVC = (device.deviceType == .external)
            #if canImport(UIKit)
            let orientationRaw = activeInterfaceOrientationRaw()
            #else
            let orientationRaw = 1
            #endif
            return ShotCameraRotationLockPolicy.fallbackCaptureAngle(
                interfaceOrientationRaw: orientationRaw,
                isExternalUVC: isUVC
            )
        }

        func refreshPreviewAngleIfNeeded() {
            guard let connection = previewLayer?.connection else { return }
            if let coordinator {
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                if connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
                return
            }
            #if canImport(UIKit)
            let fallback = CGFloat(
                ShotCameraRotationLockPolicy.fallbackCaptureAngle(
                    interfaceOrientationRaw: activeInterfaceOrientationRaw(),
                    isExternalUVC: device?.deviceType == .external
                )
            )
            if connection.isVideoRotationAngleSupported(fallback) {
                connection.videoRotationAngle = fallback
            }
            #endif
        }

        func teardown() {
            previewObservation?.invalidate()
            previewObservation = nil
            captureObservation?.invalidate()
            captureObservation = nil
            coordinator = nil
        }

        private func rebuild() {
            previewObservation?.invalidate()
            previewObservation = nil
            captureObservation?.invalidate()
            captureObservation = nil
            coordinator = nil

            guard let device else {
                refreshPreviewAngleIfNeeded()
                return
            }

            let coord = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
            coordinator = coord

            applyPreviewAngle(coord.videoRotationAngleForHorizonLevelPreview)
            onCaptureAngleChanged?(Double(coord.videoRotationAngleForHorizonLevelCapture))

            previewObservation = coord.observe(
                \.videoRotationAngleForHorizonLevelPreview,
                options: [.new]
            ) { [weak self] observed, _ in
                let angle = observed.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor [weak self] in
                    self?.applyPreviewAngle(angle)
                }
            }

            captureObservation = coord.observe(
                \.videoRotationAngleForHorizonLevelCapture,
                options: [.new]
            ) { [weak self] observed, _ in
                let angle = Double(observed.videoRotationAngleForHorizonLevelCapture)
                Task { @MainActor [weak self] in
                    self?.onCaptureAngleChanged?(angle)
                }
            }
        }

        private func applyPreviewAngle(_ angle: CGFloat) {
            guard let connection = previewLayer?.connection else { return }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        }

        #if canImport(UIKit)
        private func activeInterfaceOrientationRaw() -> Int {
            if let orientation = previewLayer?.delegate.flatMap({ ($0 as? UIView)?.window?.windowScene?.interfaceOrientation }) {
                return orientation.rawValue
            }
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            if let foreground = scenes.first(where: { $0.activationState == .foregroundActive }) {
                return foreground.interfaceOrientation.rawValue
            }
            return scenes.first?.interfaceOrientation.rawValue ?? UIInterfaceOrientation.portrait.rawValue
        }
        #endif
    }

    private var rotationObserver: RotationCoordinatorBox?

    // Protected strictly by `sessionQueue`.
    private var isConfigured = false
    private var isPreviewHeld = false
    private var currentDevice: AVCaptureDevice?
    private var currentInput: AVCaptureDeviceInput?
    private let videoOutput = AVCaptureVideoDataOutput()
    private var discoveredLenses: [ShotCameraLensOption] = []
    private var selectedLensId: String?
    private var currentResolution: ShotCameraResolutionPreset = .p720
    private var currentTorchLevel: ShotCameraTorchLevel = .off
    private var isFocusAndExposureLocked: Bool = false
    private var currentFocusPoint: CGPoint?

    private final class ActiveWriterState: @unchecked Sendable {
        let clipId: String
        let shotId: String
        let shotStartedAtMs: Int64
        let outputURL: URL
        let resolution: ShotCameraResolutionPreset
        let targetFps: Int
        let sourceKind: ShotCameraSourceKind
        let sourceDisplayName: String
        var writer: AVAssetWriter?
        var input: AVAssetWriterInput?
        var codecName: String = "hevc"
        var width: Int = 0
        var height: Int = 0
        var firstSamplePTS: CMTime?
        var lastSamplePTS: CMTime?
        var firstFrameWallMs: Int64?
        var frameCount: Int = 0
        var isFinishing: Bool = false
        var failedMessage: String?

        init(
            clipId: String,
            shotId: String,
            shotStartedAtMs: Int64,
            outputURL: URL,
            resolution: ShotCameraResolutionPreset,
            targetFps: Int,
            sourceKind: ShotCameraSourceKind,
            sourceDisplayName: String
        ) {
            self.clipId = clipId
            self.shotId = shotId
            self.shotStartedAtMs = shotStartedAtMs
            self.outputURL = outputURL
            self.resolution = resolution
            self.targetFps = targetFps
            self.sourceKind = sourceKind
            self.sourceDisplayName = sourceDisplayName
        }
    }

    init(sandbox: StorageSandbox) {
        self.scratchDirectory = sandbox.shotMediaDirectory
            .appendingPathComponent(".scratch", isDirectory: true)
            .standardizedFileURL
        super.init()
    }

    // MARK: - Video-Only Permission Helpers (Zero Microphone Access)

    static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .video)
    }

    static func requestVideoAccessIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return true
        case .notDetermined:
            return await AVCaptureDevice.requestAccess(for: .video)
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    // MARK: - Lens Discovery (Built-in + iPadOS 17+ External USB-C UVC)

    private static func discoverCameraLenses() -> [(option: ShotCameraLensOption, device: AVCaptureDevice)] {
        var deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInUltraWideCamera,
            .builtInWideAngleCamera,
            .builtInTelephotoCamera,
            .external,
        ]
        #if targetEnvironment(simulator)
        deviceTypes = [.builtInWideAngleCamera]
        #endif

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: .unspecified
        )

        var entries: [(option: ShotCameraLensOption, device: AVCaptureDevice)] = []
        var uvcIndex = 0
        var hasDedicated2x = false
        var backWideDevice: AVCaptureDevice?

        for device in discovery.devices {
            if device.deviceType == .external {
                uvcIndex += 1
                let wireId = uvcIndex == 1 ? "uvc" : "uvc-\(uvcIndex)"
                let name = device.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
                let opt = ShotCameraLensOption(
                    id: wireId,
                    wireId: wireId,
                    displayName: name.isEmpty ? "USB-C UVC" : name,
                    deviceUniqueId: device.uniqueID,
                    zoomFactor: 1.0,
                    isExternalUVC: true
                )
                entries.append((opt, device))
            }
        }

        if let ultraWide = discovery.devices.first(where: {
            $0.position == .back && $0.deviceType == .builtInUltraWideCamera
        }) {
            entries.append((
                ShotCameraLensOption(
                    id: "0.5x",
                    wireId: "0.5x",
                    displayName: "0.5×",
                    deviceUniqueId: ultraWide.uniqueID,
                    zoomFactor: 1.0,
                    isExternalUVC: false
                ),
                ultraWide
            ))
        }

        if let wide = discovery.devices.first(where: {
            $0.position == .back && $0.deviceType == .builtInWideAngleCamera
        }) {
            backWideDevice = wide
            entries.append((
                ShotCameraLensOption(
                    id: "1x",
                    wireId: "1x",
                    displayName: "1×",
                    deviceUniqueId: wide.uniqueID,
                    zoomFactor: 1.0,
                    isExternalUVC: false
                ),
                wide
            ))
        }

        if let tele = discovery.devices.first(where: {
            $0.position == .back && $0.deviceType == .builtInTelephotoCamera
        }) {
            let label = tele.localizedName.localizedCaseInsensitiveContains("2x") ? "2x" : "3x"
            if label == "2x" { hasDedicated2x = true }
            if !hasDedicated2x, let wide = backWideDevice, wide.maxAvailableVideoZoomFactor >= 2.0 {
                entries.append((
                    ShotCameraLensOption(
                        id: "2x",
                        wireId: "2x",
                        displayName: "2×",
                        deviceUniqueId: wide.uniqueID,
                        zoomFactor: 2.0,
                        isExternalUVC: false
                    ),
                    wide
                ))
            }
            entries.append((
                ShotCameraLensOption(
                    id: label,
                    wireId: label,
                    displayName: label == "2x" ? "2×" : "3×",
                    deviceUniqueId: tele.uniqueID,
                    zoomFactor: 1.0,
                    isExternalUVC: false
                ),
                tele
            ))
        } else if let wide = backWideDevice, wide.maxAvailableVideoZoomFactor >= 2.0 {
            entries.append((
                ShotCameraLensOption(
                    id: "2x",
                    wireId: "2x",
                    displayName: "2×",
                    deviceUniqueId: wide.uniqueID,
                    zoomFactor: 2.0,
                    isExternalUVC: false
                ),
                wide
            ))
        }

        if let front = discovery.devices.first(where: {
            $0.position == .front && $0.deviceType == .builtInWideAngleCamera
        }) {
            entries.append((
                ShotCameraLensOption(
                    id: "front",
                    wireId: "front",
                    displayName: "Front",
                    deviceUniqueId: front.uniqueID,
                    zoomFactor: 1.0,
                    isExternalUVC: false
                ),
                front
            ))
        }

        return entries
    }

    // MARK: - ShotCameraSource Conformance

    func capabilities() async -> ShotCameraCapabilities {
        let battery = await Self.readBatteryPercentOnMain()
        return await withCheckedContinuation { continuation in
            sessionQueue.async { [self] in
                let discovered = Self.discoverCameraLenses()
                self.discoveredLenses = discovered.map(\.option)
                let activeOpt = self.resolveLensOptionLocked(preferredId: self.selectedLensId, from: discovered)
                let activeDev = activeOpt?.device ?? self.currentDevice
                let isUVC = activeOpt?.option.isExternalUVC ?? (activeDev?.deviceType == .external)
                let sourceKind: ShotCameraSourceKind = isUVC ? .externalUVC : .localCamera
                let displayName = activeOpt?.option.isExternalUVC == true
                    ? (activeOpt?.option.displayName ?? "USB-C UVC")
                    : Self.localDeviceFriendlyName(activeDevice: activeDev)
                let caps = ShotCameraCapabilities(
                    sourceKind: sourceKind,
                    captureMode: .clip,
                    displayName: displayName,
                    lenses: discovered.map(\.option),
                    supportsLivePreview: !discovered.isEmpty,
                    supportsTorch: activeDev?.hasTorch ?? false,
                    supportsFocusLock: activeDev?.isFocusModeSupported(.locked) ?? false,
                    supportedResolutions: [.p720, .p1080],
                    batteryPercent: battery
                )
                continuation.resume(returning: caps)
            }
        }
    }

    func capturePreviewSnapshot(options: ShotCameraPreviewOptions) async throws -> Data {
        guard await Self.requestVideoAccessIfNeeded() else {
            throw ShotCameraSourceError.permissionDenied
        }

        let startedTemporarily = try await prepareSessionForCaptureOrPreview(
            resolution: currentResolution,
            lens: options.lens,
            torch: options.torch,
            focusPoint: options.focusPoint,
            holdPreview: false
        )
        await syncIdleCaptureRotationFromHorizon()
        defer {
            if startedTemporarily {
                sessionQueue.async { [self] in
                    if !self.isPreviewHeld && !self.isCurrentlyRecording() {
                        if self.captureSession.isRunning {
                            self.captureSession.stopRunning()
                        }
                    }
                }
            }
        }

        // Wait up to 1.5s for a fresh frame from the video output queue.
        let deadline = Date().addingTimeInterval(1.5)
        var capturedBuffer: CVPixelBuffer?
        while Date() < deadline {
            capturedBuffer = stateLock.withLock { latestPixelBuffer }
            if capturedBuffer != nil {
                break
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        guard let pixelBuffer = capturedBuffer else {
            throw ShotCameraSourceError.cameraUnavailable("No video frame available from camera.")
        }

        let maxWidth = max(240, min(1920, options.maxWidth ?? 960))
        guard let jpegData = encodeJPEG(pixelBuffer: pixelBuffer, maxWidth: maxWidth) else {
            throw ShotCameraSourceError.recordingFailed("Failed to encode preview snapshot JPEG.")
        }
        return jpegData
    }

    func startRecording(request: ShotCameraStartRequest) async throws -> ShotCameraStartAck {
        guard await Self.requestVideoAccessIfNeeded() else {
            throw ShotCameraSourceError.permissionDenied
        }

        if let existingClip = currentActiveClipId() {
            throw ShotCameraSourceError.alreadyRecording(existingClip)
        }

        _ = try await prepareSessionForCaptureOrPreview(
            resolution: request.resolution,
            lens: request.lens,
            torch: request.torch,
            focusPoint: nil,
            holdPreview: false
        )

        // Lock horizon-level capture rotation BEFORE arming `AVAssetWriter` so landscape & portrait
        // clips record upright without mid-shot dimension changes.
        let observedAngle = await readHorizonCaptureAngleOnMain()
        let lockedAngle = stateLock.withLock {
            rotationPolicy.beginRecording(currentObservedAngle: observedAngle)
        }
        await applyCaptureRotationAngleOnSessionQueue(lockedAngle)

        let clipId = "local-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
        try ShotCameraScratchDirectory.prepareHardenedSubdirectory(at: scratchDirectory)
        let outputURL = scratchDirectory.appendingPathComponent("\(clipId).mp4")
        try? FileManager.default.removeItem(at: outputURL)

        let (sourceKind, displayName): (ShotCameraSourceKind, String) = await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                let isUVC = self.currentDevice?.deviceType == .external
                let kind: ShotCameraSourceKind = isUVC ? .externalUVC : .localCamera
                let name = Self.localDeviceFriendlyName(activeDevice: self.currentDevice)
                cont.resume(returning: (kind, name))
            }
        }

        let writerState = ActiveWriterState(
            clipId: clipId,
            shotId: request.shotId,
            shotStartedAtMs: request.shotStartedAtMs,
            outputURL: outputURL,
            resolution: request.resolution,
            targetFps: max(15, min(60, request.fps)),
            sourceKind: sourceKind,
            sourceDisplayName: displayName
        )

        stateLock.withLock {
            activeWriter = writerState
        }

        // Wait briefly (up to 650ms) for the first video frame timestamp so `videoStartOffsetMs`
        // reflects true frame arrival without blocking extraction.
        let firstFrameMs = await awaitFirstFrameWallMs(clipId: clipId, timeoutMs: 650)
        let effectiveStartWallMs = firstFrameMs ?? Self.wallNowMs()
        let offsetMs = effectiveStartWallMs - request.shotStartedAtMs

        return ShotCameraStartAck(
            clipId: clipId,
            shotId: request.shotId,
            sourceKind: sourceKind,
            sourceDisplayName: displayName,
            videoStartOffsetMs: offsetMs,
            firstFrameCapturedAtMs: firstFrameMs,
            calibrationState: .calibrated,
            calibrationRttMs: 0,
            remotePeerId: nil
        )
    }

    func stopRecording(request: ShotCameraStopRequest) async throws -> ShotCameraCompletedClip {
        if request.tailMs > 0 {
            let clamped = min(request.tailMs, ShotCaptureSessionTracker.standardMaxTailMs)
            try? await Task.sleep(nanoseconds: UInt64(clamped) * 1_000_000)
        }

        let stateToFinish: ActiveWriterState? = stateLock.withLock {
            guard let current = activeWriter else { return nil }
            if !request.clipId.isEmpty && current.clipId != request.clipId {
                return nil
            }
            current.isFinishing = true
            activeWriter = nil
            return current
        }

        guard let finishedState = stateToFinish else {
            throw ShotCameraSourceError.notRecording
        }

        resumeFirstFrameWaiters(clipId: finishedState.clipId, timestampMs: finishedState.firstFrameWallMs)

        // Drain any in-flight sample callback before closing the AVAssetWriter.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                cont.resume()
            }
        }

        defer {
            unlockCaptureRotationAfterRecording()
            stopSessionIfNotHeld()
        }

        guard let writer = finishedState.writer,
              let input = finishedState.input,
              finishedState.frameCount > 0 else {
            try? FileManager.default.removeItem(at: finishedState.outputURL)
            let msg = finishedState.failedMessage ?? "No video frames were captured."
            throw ShotCameraSourceError.recordingFailed(msg)
        }

        if writer.status == .writing {
            input.markAsFinished()
            await writer.finishWriting()
        }

        guard writer.status == .completed else {
            let errText = writer.error?.localizedDescription ?? finishedState.failedMessage ?? "AVAssetWriter failed"
            try? FileManager.default.removeItem(at: finishedState.outputURL)
            throw ShotCameraSourceError.recordingFailed(errText)
        }

        let durationMs: Int64 = {
            if let first = finishedState.firstSamplePTS, let last = finishedState.lastSamplePTS {
                let delta = CMTimeSubtract(last, first)
                if delta.isValid && delta.seconds.isFinite && delta.seconds > 0 {
                    return Int64((delta.seconds * 1000.0).rounded())
                }
            }
            let est = Double(finishedState.frameCount) / Double(max(1, finishedState.targetFps)) * 1000.0
            return Int64(est.rounded())
        }()

        let effectiveFps: Double = durationMs > 0
            ? min(60.0, max(1.0, Double(finishedState.frameCount) / (Double(durationMs) / 1000.0)))
            : Double(finishedState.targetFps)

        let (sizeBytes, sha256) = try Self.fileSizeAndSHA256(at: finishedState.outputURL)
        let firstWall = finishedState.firstFrameWallMs ?? finishedState.shotStartedAtMs
        let videoStartOffsetMs = firstWall - finishedState.shotStartedAtMs

        return ShotCameraCompletedClip(
            clipId: finishedState.clipId,
            shotId: finishedState.shotId,
            sourceKind: finishedState.sourceKind,
            sourceDisplayName: finishedState.sourceDisplayName,
            videoFileURL: finishedState.outputURL,
            durationMs: durationMs,
            videoStartOffsetMs: videoStartOffsetMs,
            firstFrameCapturedAtMs: finishedState.firstFrameWallMs,
            calibrationState: .calibrated,
            calibrationRttMs: 0,
            width: finishedState.width,
            height: finishedState.height,
            fps: effectiveFps,
            codec: finishedState.codecName,
            sizeBytes: sizeBytes,
            sha256: sha256,
            transferState: .ready,
            remotePeerId: nil,
            remoteClipId: nil,
            lastError: nil
        )
    }

    func cancelRecording(clipId: String) async {
        let cancelled: ActiveWriterState? = stateLock.withLock {
            guard let current = activeWriter else { return nil }
            if !clipId.isEmpty && current.clipId != clipId {
                return nil
            }
            current.isFinishing = true
            activeWriter = nil
            return current
        }

        if let cancelled {
            resumeFirstFrameWaiters(clipId: cancelled.clipId, timestampMs: nil)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                sampleQueue.async {
                    cancelled.writer?.cancelWriting()
                    try? FileManager.default.removeItem(at: cancelled.outputURL)
                    cont.resume()
                }
            }
        }
        unlockCaptureRotationAfterRecording()
        stopSessionIfNotHeld()
    }

    // MARK: - Preview Layer Binding & Horizon-Level Rotation Sync

    @MainActor
    func attachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        let box = ensureRotationObserverOnMain()
        box.attachPreviewLayer(layer)
        sessionQueue.async { [weak self] in
            guard let self, let device = self.currentDevice else { return }
            Task { @MainActor [weak self] in
                self?.ensureRotationObserverOnMain().updateDevice(device)
            }
        }
    }

    @MainActor
    func detachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        rotationObserver?.detachPreviewLayer(layer)
    }

    @MainActor
    private func ensureRotationObserverOnMain() -> RotationCoordinatorBox {
        if let existing = rotationObserver {
            return existing
        }
        let box = RotationCoordinatorBox()
        box.onCaptureAngleChanged = { [weak self] observedAngle in
            guard let self else { return }
            let angleToApply: Double? = self.stateLock.withLock {
                self.rotationPolicy.updateObservedHorizonAngle(observedAngle)
            }
            if let angleToApply {
                self.sessionQueue.async { [weak self] in
                    self?.applyVideoOutputRotationLocked(angle: angleToApply)
                }
            }
        }
        rotationObserver = box
        return box
    }

    private func readHorizonCaptureAngleOnMain() async -> Double? {
        await MainActor.run { [weak self] in
            guard let self else { return nil }
            let box = self.ensureRotationObserverOnMain()
            return box.currentHorizonCaptureAngle()
        }
    }

    private func syncIdleCaptureRotationFromHorizon() async {
        guard let observedAngle = await readHorizonCaptureAngleOnMain() else { return }
        let angleToApply: Double? = stateLock.withLock {
            rotationPolicy.updateObservedHorizonAngle(observedAngle)
        }
        if let angleToApply {
            await applyCaptureRotationAngleOnSessionQueue(angleToApply)
        }
    }

    private func applyCaptureRotationAngleOnSessionQueue(_ angle: Double) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                self.applyVideoOutputRotationLocked(angle: angle)
                cont.resume()
            }
        }
    }

    private func unlockCaptureRotationAfterRecording() {
        let deferredAngle = stateLock.withLock {
            rotationPolicy.endRecording()
        }
        if let deferredAngle {
            sessionQueue.async { [weak self] in
                self?.applyVideoOutputRotationLocked(angle: deferredAngle)
            }
        }
    }

    private func applyVideoOutputRotationLocked(angle: Double) {
        guard let connection = videoOutput.connection(with: .video) else { return }
        let target = CGFloat(ShotCameraRotationLockPolicy.normalizedQuarterTurn(angle))
        if connection.isVideoRotationAngleSupported(target) {
            if connection.videoRotationAngle != target {
                connection.videoRotationAngle = target
            }
        } else if connection.isVideoRotationAngleSupported(0) {
            connection.videoRotationAngle = 0
        }
    }

    // MARK: - Live Preview & Optical Framing Controls (For Viewfinder & Companion Screen)

    func startPreviewSession(resolution: ShotCameraResolutionPreset) async -> Bool {
        guard await Self.requestVideoAccessIfNeeded() else { return false }
        do {
            _ = try await prepareSessionForCaptureOrPreview(
                resolution: resolution,
                lens: selectedLensId,
                torch: nil,
                focusPoint: nil,
                holdPreview: true
            )
            return true
        } catch {
            return false
        }
    }

    func stopPreviewSessionIfIdle() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                self.isPreviewHeld = false
                if !self.isCurrentlyRecording() {
                    self.applyTorchLocked(.off)
                    if self.captureSession.isRunning {
                        self.captureSession.stopRunning()
                    }
                    self.stateLock.lock()
                    self.latestPixelBuffer = nil
                    self.stateLock.unlock()
                }
                cont.resume()
            }
        }
    }

    func currentFramingState() async -> ShotCameraFramingState {
        await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                let discovered = Self.discoverCameraLenses()
                self.discoveredLenses = discovered.map(\.option)
                cont.resume(returning: self.buildFramingStateLocked())
            }
        }
    }

    func selectLens(_ wireId: String) async -> ShotCameraFramingState {
        await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                self.selectedLensId = wireId
                if self.isConfigured {
                    _ = try? self.reconfigureInputLocked(preferredLensId: wireId, resolution: self.currentResolution)
                } else {
                    self.discoveredLenses = Self.discoverCameraLenses().map(\.option)
                }
                cont.resume(returning: self.buildFramingStateLocked())
            }
        }
    }

    func focusAndExpose(at normalizedPoint: CGPoint, lock: Bool) async -> ShotCameraFramingState {
        await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                let clamped = CGPoint(
                    x: min(1.0, max(0.0, normalizedPoint.x)),
                    y: min(1.0, max(0.0, normalizedPoint.y))
                )
                self.currentFocusPoint = clamped
                self.isFocusAndExposureLocked = lock
                self.applyFocusLocked(point: clamped, lock: lock)
                cont.resume(returning: self.buildFramingStateLocked())
            }
        }
    }

    func setFocusAndExposureLocked(_ locked: Bool) async -> ShotCameraFramingState {
        await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                self.isFocusAndExposureLocked = locked
                self.applyFocusLocked(point: self.currentFocusPoint ?? CGPoint(x: 0.5, y: 0.5), lock: locked)
                cont.resume(returning: self.buildFramingStateLocked())
            }
        }
    }

    func setTorchLevel(_ level: ShotCameraTorchLevel) async -> ShotCameraFramingState {
        await withCheckedContinuation { cont in
            sessionQueue.async { [self] in
                self.currentTorchLevel = level
                self.applyTorchLocked(level)
                cont.resume(returning: self.buildFramingStateLocked())
            }
        }
    }

    // MARK: - Session Configuration Internals (sessionQueue)

    private func prepareSessionForCaptureOrPreview(
        resolution: ShotCameraResolutionPreset,
        lens: String?,
        torch: ShotCameraTorchLevel?,
        focusPoint: CGPoint?,
        holdPreview: Bool
    ) async throws -> Bool {
        try await withCheckedThrowingContinuation { cont in
            sessionQueue.async { [self] in
                do {
                    if holdPreview {
                        self.isPreviewHeld = true
                    }
                    if let lens, !lens.isEmpty {
                        self.selectedLensId = lens
                    }
                    self.currentResolution = resolution

                    if !self.isConfigured {
                        self.captureSession.automaticallyConfiguresApplicationAudioSession = false
                    }

                    try self.reconfigureInputLocked(
                        preferredLensId: self.selectedLensId,
                        resolution: resolution
                    )

                    if let focusPoint {
                        self.currentFocusPoint = focusPoint
                        self.applyFocusLocked(point: focusPoint, lock: self.isFocusAndExposureLocked)
                    }
                    if let torch {
                        self.currentTorchLevel = torch
                        self.applyTorchLocked(torch)
                    } else if self.currentTorchLevel != .off {
                        self.applyTorchLocked(self.currentTorchLevel)
                    }

                    let wasRunning = self.captureSession.isRunning
                    if !wasRunning {
                        self.captureSession.startRunning()
                    }
                    cont.resume(returning: !wasRunning && !holdPreview)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    private func reconfigureInputLocked(
        preferredLensId: String?,
        resolution: ShotCameraResolutionPreset
    ) throws {
        let discovered = Self.discoverCameraLenses()
        discoveredLenses = discovered.map(\.option)
        guard let resolved = resolveLensOptionLocked(preferredId: preferredLensId, from: discovered) else {
            throw ShotCameraSourceError.cameraUnavailable("No video camera device found.")
        }

        let targetDevice = resolved.device
        let targetOption = resolved.option
        selectedLensId = targetOption.wireId

        captureSession.beginConfiguration()
        defer { captureSession.commitConfiguration() }

        let targetPreset: AVCaptureSession.Preset = resolution == .p1080 ? .hd1920x1080 : .hd1280x720
        if captureSession.canSetSessionPreset(targetPreset) {
            captureSession.sessionPreset = targetPreset
        } else if captureSession.canSetSessionPreset(.high) {
            captureSession.sessionPreset = .high
        }

        if currentDevice?.uniqueID != targetDevice.uniqueID {
            if let existingInput = currentInput {
                captureSession.removeInput(existingInput)
                currentInput = nil
            }
            let newInput = try AVCaptureDeviceInput(device: targetDevice)
            guard captureSession.canAddInput(newInput) else {
                throw ShotCameraSourceError.cameraUnavailable("Cannot attach camera input to capture session.")
            }
            captureSession.addInput(newInput)
            currentInput = newInput
            currentDevice = targetDevice
        }

        if !isConfigured {
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: sampleQueue)
            if captureSession.canAddOutput(videoOutput) {
                captureSession.addOutput(videoOutput)
            }
            isConfigured = true
        }

        if let connection = videoOutput.connection(with: .video) {
            let initialAngle: Double = stateLock.withLock {
                if targetDevice.deviceType == .external && !rotationPolicy.isRecording {
                    _ = rotationPolicy.updateObservedHorizonAngle(0)
                }
                return rotationPolicy.appliedCaptureAngle
            }
            applyVideoOutputRotationLocked(angle: initialAngle)
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = (targetDevice.position == .front)
            }
        }
        Task { @MainActor [weak self, targetDevice] in
            self?.ensureRotationObserverOnMain().updateDevice(targetDevice)
        }

        // Apply digital zoom factor (e.g. lossless 2x on back wide camera).
        do {
            try targetDevice.lockForConfiguration()
            let clampedZoom = min(
                max(targetDevice.minAvailableVideoZoomFactor, targetOption.zoomFactor),
                targetDevice.maxAvailableVideoZoomFactor
            )
            targetDevice.videoZoomFactor = clampedZoom
            targetDevice.unlockForConfiguration()
        } catch {
            // Non-fatal optical zoom failure.
        }
    }

    private func resolveLensOptionLocked(
        preferredId: String?,
        from discovered: [(option: ShotCameraLensOption, device: AVCaptureDevice)]
    ) -> (option: ShotCameraLensOption, device: AVCaptureDevice)? {
        if let preferredId,
           let exact = discovered.first(where: { $0.option.wireId == preferredId || $0.option.id == preferredId }) {
            return exact
        }
        if let uvc = discovered.first(where: { $0.option.isExternalUVC }) {
            return uvc
        }
        if let mainWide = discovered.first(where: { $0.option.wireId == "1x" }) {
            return mainWide
        }
        return discovered.first
    }

    private func applyFocusLocked(point: CGPoint, lock: Bool) {
        guard let device = currentDevice else { return }
        do {
            try device.lockForConfiguration()
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
            }
            if lock {
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                } else if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }
                if device.isExposureModeSupported(.autoExpose) {
                    device.exposureMode = .autoExpose
                } else if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            } else {
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.unlockForConfiguration()
        } catch {
            // Non-fatal hardware lock failure.
        }
    }

    private func applyTorchLocked(_ level: ShotCameraTorchLevel) {
        guard let device = currentDevice, device.hasTorch else { return }
        do {
            try device.lockForConfiguration()
            switch level {
            case .off:
                if device.isTorchModeSupported(.off) {
                    device.torchMode = .off
                }
            case .low:
                try device.setTorchModeOn(level: min(0.25, AVCaptureDevice.maxAvailableTorchLevel))
            case .medium:
                try device.setTorchModeOn(level: min(0.55, AVCaptureDevice.maxAvailableTorchLevel))
            case .high:
                try device.setTorchModeOn(level: min(0.95, AVCaptureDevice.maxAvailableTorchLevel))
            }
            device.unlockForConfiguration()
        } catch {
            // Non-fatal torch error (e.g. thermal throttle).
        }
    }

    private func buildFramingStateLocked() -> ShotCameraFramingState {
        let isUVC = currentDevice?.deviceType == .external
        return ShotCameraFramingState(
            selectedLensId: selectedLensId ?? discoveredLenses.first?.wireId,
            torchLevel: currentTorchLevel,
            isFocusAndExposureLocked: isFocusAndExposureLocked,
            focusPoint: currentFocusPoint,
            availableLenses: discoveredLenses,
            supportsTorch: currentDevice?.hasTorch ?? false,
            supportsFocusLock: currentDevice?.isFocusModeSupported(.locked) ?? false,
            activeSourceKind: isUVC ? .externalUVC : .localCamera
        )
    }

    private func stopSessionIfNotHeld() {
        sessionQueue.async { [self] in
            if !self.isPreviewHeld && !self.isCurrentlyRecording() {
                self.applyTorchLocked(.off)
                if self.captureSession.isRunning {
                    self.captureSession.stopRunning()
                }
            }
        }
    }

    private func isCurrentlyRecording() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeWriter != nil
    }

    private func currentActiveClipId() -> String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return activeWriter?.clipId
    }

    private func awaitFirstFrameWallMs(clipId: String, timeoutMs: Int64) async -> Int64? {
        if let immediate = stateLock.withLock({ () -> Int64? in
            guard let active = activeWriter, active.clipId == clipId else { return nil }
            return active.firstFrameWallMs
        }) {
            return immediate
        }

        enum WaitDecision {
            case resolved(Int64?)
            case registered
        }

        return await withCheckedContinuation { cont in
            let decision: WaitDecision = stateLock.withLock {
                guard let active = activeWriter, active.clipId == clipId else {
                    return .resolved(nil)
                }
                if let ts = active.firstFrameWallMs {
                    return .resolved(ts)
                }
                firstFrameWaiters[clipId, default: []].append(cont)
                return .registered
            }

            switch decision {
            case .resolved(let value):
                cont.resume(returning: value)
            case .registered:
                DispatchQueue.global(qos: .userInitiated).asyncAfter(
                    deadline: .now() + .milliseconds(Int(timeoutMs))
                ) { [weak self] in
                    self?.resumeFirstFrameWaiters(clipId: clipId, timestampMs: nil)
                }
            }
        }
    }

    private func resumeFirstFrameWaiters(clipId: String, timestampMs: Int64?) {
        stateLock.lock()
        let waiters = firstFrameWaiters.removeValue(forKey: clipId) ?? []
        stateLock.unlock()
        for waiter in waiters {
            waiter.resume(returning: timestampMs)
        }
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (sampleQueue)

    @objc func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        stateLock.lock()
        latestPixelBuffer = pixelBuffer
        let writerState = activeWriter
        stateLock.unlock()

        guard let writerState, !writerState.isFinishing else { return }
        appendSample(sampleBuffer, pixelBuffer: pixelBuffer, to: writerState)
    }

    private func appendSample(
        _ sampleBuffer: CMSampleBuffer,
        pixelBuffer: CVPixelBuffer,
        to state: ActiveWriterState
    ) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        if state.writer == nil {
            let width = CVPixelBufferGetWidth(pixelBuffer)
            let height = CVPixelBufferGetHeight(pixelBuffer)
            guard width > 0, height > 0 else { return }

            do {
                let writer = try AVAssetWriter(outputURL: state.outputURL, fileType: .mp4)
                writer.shouldOptimizeForNetworkUse = true

                let hevcSettings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.hevc,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: state.resolution == .p1080
                            ? Self.hevcBitrate1080p
                            : Self.hevcBitrate720p,
                        AVVideoExpectedSourceFrameRateKey: state.targetFps,
                    ],
                ]
                let h264Settings: [String: Any] = [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                    AVVideoCompressionPropertiesKey: [
                        AVVideoAverageBitRateKey: state.resolution == .p1080
                            ? Self.h264Bitrate1080p
                            : Self.h264Bitrate720p,
                        AVVideoExpectedSourceFrameRateKey: state.targetFps,
                    ],
                ]

                let chosenSettings: [String: Any]
                if writer.canApply(outputSettings: hevcSettings, forMediaType: .video) {
                    chosenSettings = hevcSettings
                    state.codecName = "hevc"
                } else {
                    chosenSettings = h264Settings
                    state.codecName = "h264"
                }

                let input = AVAssetWriterInput(mediaType: .video, outputSettings: chosenSettings)
                input.expectsMediaDataInRealTime = true
                guard writer.canAdd(input) else {
                    state.failedMessage = "Unable to add video input to AVAssetWriter."
                    return
                }
                writer.add(input)
                guard writer.startWriting() else {
                    state.failedMessage = writer.error?.localizedDescription ?? "AVAssetWriter failed to start."
                    return
                }
                writer.startSession(atSourceTime: pts)
                state.writer = writer
                state.input = input
                state.width = width
                state.height = height
                state.firstSamplePTS = pts
            } catch {
                state.failedMessage = error.localizedDescription
                return
            }
        }

        guard let writer = state.writer,
              let input = state.input,
              writer.status == .writing,
              input.isReadyForMoreMediaData else {
            return
        }

        if input.append(sampleBuffer) {
            state.lastSamplePTS = pts
            state.frameCount += 1
            if state.firstFrameWallMs == nil {
                // Convert hardware capture PTS (anchored to `CMClockGetHostTimeClock()`) to wall-clock ms,
                // subtracting ISP / queue / AVAssetWriter setup latency (typically 50–150 ms).
                // Guarded to `< 2.0s` so external UVC cameras on non-host clocks fall back cleanly to 0 lag.
                let hostNowSec = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()))
                let ptsSec = CMTimeGetSeconds(pts)
                let captureLagMs: Int64 = (hostNowSec.isFinite && ptsSec.isFinite && hostNowSec >= ptsSec && (hostNowSec - ptsSec) < 2.0)
                    ? Int64(((hostNowSec - ptsSec) * 1_000.0).rounded())
                    : 0
                let wallMs = Self.wallNowMs() - captureLagMs
                state.firstFrameWallMs = wallMs
                resumeFirstFrameWaiters(clipId: state.clipId, timestampMs: wallMs)
            }
        } else if let err = writer.error {
            state.failedMessage = err.localizedDescription
        }
    }

    // MARK: - JPEG Encoding & File Helpers

    private func encodeJPEG(pixelBuffer: CVPixelBuffer, maxWidth: Int) -> Data? {
        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        if extent.width > CGFloat(maxWidth) {
            let scale = CGFloat(maxWidth) / extent.width
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }

        for quality in [0.80, 0.65, 0.50, 0.35] {
            let mutable = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(
                mutable as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else {
                continue
            }
            let props: [CFString: Any] = [
                kCGImageDestinationLossyCompressionQuality: quality,
            ]
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            guard CGImageDestinationFinalize(dest) else { continue }
            let data = mutable as Data
            if data.count <= ShotCameraProtocol.maxSnapshotBytes {
                return data
            }
        }
        return nil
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

    private static func wallNowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }

    private static func localDeviceFriendlyName(activeDevice: AVCaptureDevice?) -> String {
        if let activeDevice, activeDevice.deviceType == .external {
            let trimmed = activeDevice.localizedName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "USB-C UVC" : trimmed
        }
        return "Local Camera"
    }

    private static func readBatteryPercentOnMain() async -> Int? {
        #if canImport(UIKit)
        return await MainActor.run {
            let dev = UIDevice.current
            let prev = dev.isBatteryMonitoringEnabled
            if !prev { dev.isBatteryMonitoringEnabled = true }
            let level = dev.batteryLevel
            if !prev { dev.isBatteryMonitoringEnabled = false }
            guard level >= 0 else { return nil }
            return Int((level * 100.0).rounded())
        }
        #else
        return nil
        #endif
    }
}

// MARK: - Local Companion Server Delegate (5-Clip / 24h Temp Spool for iPhone Companion Mode)

/// Bridges `ShotCameraServerHost` HTTP routes (`/snapshot`, `/start`, `/stop`, `/clip/{clipId}`, `DELETE`)
/// onto `LocalAVShotCameraSource` with a bounded sandbox-local 5-clip / 24h temporary spool.
actor LocalCompanionServerDelegate: ShotCameraServerDelegate {
    private struct SpooledClipRecord: Sendable {
        let clipId: String
        let shotId: String
        let fileURL: URL
        let durationMs: Int64
        let sizeBytes: Int64
        let sha256: String
        let width: Int
        let height: Int
        let fps: Double
        let codec: String
        let createdAtMs: Int64
        let recordingFirstFrameAtMs: Int64?
    }

    private let source: LocalAVShotCameraSource
    private let spoolDirectory: URL
    private let onRecordingStateChanged: (@Sendable (Bool, String?) async -> Void)?

    private var activeClipId: String?
    private var activeShotId: String?
    private var spooledClips: [String: SpooledClipRecord] = [:]
    private var spooledOrder: [String] = []

    init(
        source: LocalAVShotCameraSource,
        sandbox: StorageSandbox,
        onRecordingStateChanged: (@Sendable (Bool, String?) async -> Void)? = nil
    ) {
        self.source = source
        self.spoolDirectory = sandbox.shotMediaDirectory
            .appendingPathComponent(".spool", isDirectory: true)
            .standardizedFileURL
        self.onRecordingStateChanged = onRecordingStateChanged
    }

    func currentCapabilities() async -> ShotCameraServerCapabilities {
        let caps = await source.capabilities()
        return ShotCameraServerCapabilities(
            kind: .iphoneCompanion,
            mode: .clip,
            lenses: caps.lenses.map(\.wireId),
            supportsTorch: caps.supportsTorch,
            batteryPercent: caps.batteryPercent
        )
    }

    func captureSnapshot(options: ShotCameraSnapshotOptions) async throws -> Data {
        let focusPoint: CGPoint?
        if let fx = options.focusX, let fy = options.focusY {
            focusPoint = CGPoint(x: fx, y: fy)
        } else {
            focusPoint = nil
        }
        do {
            return try await source.capturePreviewSnapshot(options: ShotCameraPreviewOptions(
                lens: options.lens,
                torch: options.torch,
                focusPoint: focusPoint,
                maxWidth: options.maxWidth ?? 960
            ))
        } catch {
            throw ShotCameraServerDelegateError.captureFailed(error.localizedDescription)
        }
    }

    func startLocalClip(request: ShotCameraStartRequest) async throws -> ShotCameraStartResponse {
        if let existing = activeClipId {
            throw ShotCameraServerDelegateError.busyRecording("Already recording \(existing)")
        }
        let receivedAtMs = Self.wallNowMs()
        do {
            let ack = try await source.startRecording(request: request)
            activeClipId = ack.clipId
            activeShotId = request.shotId
            let repliedAtMs = max(receivedAtMs, Self.wallNowMs())
            await onRecordingStateChanged?(true, request.shotId)
            return ShotCameraStartResponse(
                clipId: ack.clipId,
                shotId: request.shotId,
                serverReceivedAtMs: receivedAtMs,
                recordingFirstFrameAtMs: ack.firstFrameCapturedAtMs,
                serverRepliedAtMs: repliedAtMs
            )
        } catch {
            throw ShotCameraServerDelegateError.captureFailed(error.localizedDescription)
        }
    }

    func stopLocalClip(request: ShotCameraStopRequest) async throws -> ShotCameraStopResponse {
        do {
            let completed = try await source.stopRecording(request: request)
            if activeClipId == completed.clipId || activeClipId == request.clipId {
                activeClipId = nil
                activeShotId = nil
            }
            await onRecordingStateChanged?(false, nil)

            guard let tempURL = completed.videoFileURL else {
                throw ShotCameraServerDelegateError.captureFailed("Completed clip missing video file.")
            }

            try ensureSpoolDirectoryLocked()
            let spooledURL = spoolDirectory.appendingPathComponent("\(completed.clipId).mp4")
            try? FileManager.default.removeItem(at: spooledURL)
            try FileManager.default.moveItem(at: tempURL, to: spooledURL)

            let record = SpooledClipRecord(
                clipId: completed.clipId,
                shotId: completed.shotId,
                fileURL: spooledURL,
                durationMs: completed.durationMs,
                sizeBytes: completed.sizeBytes,
                sha256: completed.sha256,
                width: completed.width,
                height: completed.height,
                fps: completed.fps,
                codec: completed.codec,
                createdAtMs: Self.wallNowMs(),
                recordingFirstFrameAtMs: completed.firstFrameCapturedAtMs
            )
            spooledClips[record.clipId] = record
            spooledOrder.removeAll { $0 == record.clipId }
            spooledOrder.append(record.clipId)
            pruneSpoolLocked()

            return ShotCameraStopResponse(
                clipId: record.clipId,
                status: .ready,
                durationMs: record.durationMs,
                sizeBytes: record.sizeBytes,
                sha256: record.sha256,
                width: record.width,
                height: record.height,
                fps: record.fps,
                codec: record.codec,
                recordingFirstFrameAtMs: record.recordingFirstFrameAtMs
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
        if let rec = spooledClips[clipId] {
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
                codec: rec.codec,
                recordingFirstFrameAtMs: rec.recordingFirstFrameAtMs
            )
        }
        if activeClipId == clipId {
            return ShotCameraClipStatusResponse(
                clipId: clipId,
                shotId: activeShotId ?? "",
                status: .finalizing
            )
        }
        return nil
    }

    func readClipRange(clipId: String, offset: Int64, length: Int) async throws -> ShotCameraClipSlice {
        pruneSpoolLocked()
        guard ShotCameraProtocol.isValidClipId(clipId),
              let rec = spooledClips[clipId] else {
            throw ShotCameraServerDelegateError.notFound(clipId)
        }
        guard offset >= 0, offset < rec.sizeBytes else {
            throw ShotCameraServerDelegateError.rangeNotSatisfiable(totalBytes: rec.sizeBytes)
        }
        let cappedLength = min(
            max(1, length),
            ShotCameraProtocol.maxServerRangeSliceBytes,
            Int(min(Int64(Int.max), rec.sizeBytes - offset))
        )
        let handle = try FileHandle(forReadingFrom: rec.fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: cappedLength) ?? Data()
        return ShotCameraClipSlice(
            data: data,
            totalBytes: rec.sizeBytes,
            sha256: rec.sha256,
            contentType: "video/mp4"
        )
    }

    func deleteClip(clipId: String) async throws -> Bool {
        guard let removed = spooledClips.removeValue(forKey: clipId) else {
            return false
        }
        spooledOrder.removeAll { $0 == clipId }
        try? FileManager.default.removeItem(at: removed.fileURL)
        return true
    }

    func clearSpoolForSandboxOrRestore() async {
        if let active = activeClipId {
            await source.cancelRecording(clipId: active)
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

    // MARK: - Spool Hygiene (Max 5 Clips / 24h TTL)

    private func ensureSpoolDirectoryLocked() throws {
        try ShotCameraScratchDirectory.prepareHardenedSubdirectory(at: spoolDirectory)
    }

    private func pruneSpoolLocked() {
        let now = Self.wallNowMs()
        let expiredIds = spooledClips.values
            .filter { now - $0.createdAtMs > ShotCameraProtocol.spoolTTLMs }
            .map(\.clipId)
        for id in expiredIds {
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
