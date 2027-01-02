import CoreGraphics
import Foundation
import HoyiData
import HoyiNetwork

// MARK: - User-Facing Capture Mode

/// High-level extraction video capture source mode selected by the user in Device Hub.
enum ShotCameraMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case off = "off"
    case local = "local"
    case remoteCompanion = "remote_companion"
}

// MARK: - Lens, Framing & Companion Status Models

/// Describes a selectable physical/virtual lens or external USB-C UVC camera.
struct ShotCameraLensOption: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let wireId: String
    let displayName: String
    let deviceUniqueId: String?
    let zoomFactor: CGFloat
    let isExternalUVC: Bool

    init(
        id: String? = nil,
        wireId: String,
        displayName: String,
        deviceUniqueId: String? = nil,
        zoomFactor: CGFloat = 1.0,
        isExternalUVC: Bool = false
    ) {
        self.id = id ?? wireId
        self.wireId = wireId
        self.displayName = displayName
        self.deviceUniqueId = deviceUniqueId
        self.zoomFactor = max(1.0, zoomFactor)
        self.isExternalUVC = isExternalUVC
    }
}

/// Capabilities exposed by a `ShotCameraSource` implementation.
struct ShotCameraCapabilities: Equatable, Hashable, Sendable {
    let sourceKind: ShotCameraSourceKind
    let captureMode: ShotCameraCaptureMode
    let displayName: String
    let lenses: [ShotCameraLensOption]
    let supportsLivePreview: Bool
    let supportsTorch: Bool
    let supportsFocusLock: Bool
    let supportedResolutions: [ShotCameraResolutionPreset]
    let batteryPercent: Int?

    init(
        sourceKind: ShotCameraSourceKind,
        captureMode: ShotCameraCaptureMode = .clip,
        displayName: String,
        lenses: [ShotCameraLensOption] = [],
        supportsLivePreview: Bool = false,
        supportsTorch: Bool = false,
        supportsFocusLock: Bool = false,
        supportedResolutions: [ShotCameraResolutionPreset] = [.p720, .p1080],
        batteryPercent: Int? = nil
    ) {
        self.sourceKind = sourceKind
        self.captureMode = captureMode
        self.displayName = displayName
        self.lenses = lenses
        self.supportsLivePreview = supportsLivePreview
        self.supportsTorch = supportsTorch
        self.supportsFocusLock = supportsFocusLock
        self.supportedResolutions = supportedResolutions
        self.batteryPercent = batteryPercent
    }
}

/// Options applied when capturing a pre-brew framing preview snapshot.
struct ShotCameraPreviewOptions: Equatable, Hashable, Sendable {
    let lens: String?
    let torch: ShotCameraTorchLevel?
    let focusPoint: CGPoint?
    let maxWidth: Int?

    init(
        lens: String? = nil,
        torch: ShotCameraTorchLevel? = nil,
        focusPoint: CGPoint? = nil,
        maxWidth: Int? = 960
    ) {
        self.lens = lens
        self.torch = torch
        self.focusPoint = focusPoint
        self.maxWidth = maxWidth
    }

    func toWireOptions() -> ShotCameraSnapshotOptions {
        ShotCameraSnapshotOptions(
            lens: lens,
            torch: torch,
            focusX: focusPoint.map { Double($0.x) },
            focusY: focusPoint.map { Double($0.y) },
            maxWidth: maxWidth
        )
    }
}

/// Current framing / optical control state surfaced to SwiftUI preview and Companion screens.
struct ShotCameraFramingState: Equatable, Hashable, Sendable {
    static let `default` = ShotCameraFramingState()

    var selectedLensId: String?
    var torchLevel: ShotCameraTorchLevel
    var isFocusAndExposureLocked: Bool
    var focusPoint: CGPoint?
    var availableLenses: [ShotCameraLensOption]
    var supportsTorch: Bool
    var supportsFocusLock: Bool
    var activeSourceKind: ShotCameraSourceKind

    init(
        selectedLensId: String? = nil,
        torchLevel: ShotCameraTorchLevel = .off,
        isFocusAndExposureLocked: Bool = false,
        focusPoint: CGPoint? = nil,
        availableLenses: [ShotCameraLensOption] = [],
        supportsTorch: Bool = false,
        supportsFocusLock: Bool = false,
        activeSourceKind: ShotCameraSourceKind = .localCamera
    ) {
        self.selectedLensId = selectedLensId
        self.torchLevel = torchLevel
        self.isFocusAndExposureLocked = isFocusAndExposureLocked
        self.focusPoint = focusPoint
        self.availableLenses = availableLenses
        self.supportsTorch = supportsTorch
        self.supportsFocusLock = supportsFocusLock
        self.activeSourceKind = activeSourceKind
    }
}

/// Consolidated status snapshot for the iPhone full-screen Companion Camera screen.
struct ShotCameraCompanionStatus: Equatable, Hashable, Sendable {
    let isActive: Bool
    let isServerRunning: Bool
    let boundPort: UInt16?
    let lanHost: String?
    let isRecording: Bool
    let activeShotId: String?
    let recordingElapsedSeconds: Int
    let isBleAutoReconnectPaused: Bool
    let activePin: ShotCameraActivePinInfo?
    let qrURI: String?
    let pairedPeerCount: Int
    let pendingPairCount: Int

    init(
        isActive: Bool = false,
        isServerRunning: Bool = false,
        boundPort: UInt16? = nil,
        lanHost: String? = nil,
        isRecording: Bool = false,
        activeShotId: String? = nil,
        recordingElapsedSeconds: Int = 0,
        isBleAutoReconnectPaused: Bool = false,
        activePin: ShotCameraActivePinInfo? = nil,
        qrURI: String? = nil,
        pairedPeerCount: Int = 0,
        pendingPairCount: Int = 0
    ) {
        self.isActive = isActive
        self.isServerRunning = isServerRunning
        self.boundPort = boundPort
        self.lanHost = lanHost
        self.isRecording = isRecording
        self.activeShotId = activeShotId
        self.recordingElapsedSeconds = recordingElapsedSeconds
        self.isBleAutoReconnectPaused = isBleAutoReconnectPaused
        self.activePin = activePin
        self.qrURI = qrURI
        self.pairedPeerCount = pairedPeerCount
        self.pendingPairCount = pendingPairCount
    }
}

// MARK: - Capture Lifecycle Payloads & Errors

/// Acknowledgement returned when a `ShotCameraSource` begins recording a shot.
struct ShotCameraStartAck: Equatable, Hashable, Sendable {
    let clipId: String
    let shotId: String
    let sourceKind: ShotCameraSourceKind
    let sourceDisplayName: String
    let videoStartOffsetMs: Int64
    let firstFrameCapturedAtMs: Int64?
    let calibrationState: ShotMediaCalibrationState
    let calibrationRttMs: Int?
    let remotePeerId: String?

    init(
        clipId: String,
        shotId: String,
        sourceKind: ShotCameraSourceKind,
        sourceDisplayName: String,
        videoStartOffsetMs: Int64,
        firstFrameCapturedAtMs: Int64? = nil,
        calibrationState: ShotMediaCalibrationState,
        calibrationRttMs: Int? = nil,
        remotePeerId: String? = nil
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.sourceKind = sourceKind
        self.sourceDisplayName = sourceDisplayName
        self.videoStartOffsetMs = videoStartOffsetMs
        self.firstFrameCapturedAtMs = firstFrameCapturedAtMs
        self.calibrationState = calibrationState
        self.calibrationRttMs = calibrationRttMs
        self.remotePeerId = remotePeerId
    }
}

/// Completed (or transfer-pending) clip artifact produced when a `ShotCameraSource` finishes recording.
struct ShotCameraCompletedClip: Equatable, Hashable, Sendable {
    let clipId: String
    let shotId: String
    let sourceKind: ShotCameraSourceKind
    let sourceDisplayName: String
    let videoFileURL: URL?
    let durationMs: Int64
    let videoStartOffsetMs: Int64
    let firstFrameCapturedAtMs: Int64?
    let calibrationState: ShotMediaCalibrationState
    let calibrationRttMs: Int?
    let width: Int
    let height: Int
    let fps: Double
    let codec: String
    let sizeBytes: Int64
    let sha256: String
    let transferState: ShotMediaTransferState
    let remotePeerId: String?
    let remoteClipId: String?
    let lastError: String?

    init(
        clipId: String,
        shotId: String,
        sourceKind: ShotCameraSourceKind,
        sourceDisplayName: String,
        videoFileURL: URL?,
        durationMs: Int64,
        videoStartOffsetMs: Int64,
        firstFrameCapturedAtMs: Int64? = nil,
        calibrationState: ShotMediaCalibrationState,
        calibrationRttMs: Int? = nil,
        width: Int,
        height: Int,
        fps: Double,
        codec: String = "h264",
        sizeBytes: Int64,
        sha256: String,
        transferState: ShotMediaTransferState = .ready,
        remotePeerId: String? = nil,
        remoteClipId: String? = nil,
        lastError: String? = nil
    ) {
        self.clipId = clipId
        self.shotId = shotId
        self.sourceKind = sourceKind
        self.sourceDisplayName = sourceDisplayName
        self.videoFileURL = videoFileURL
        self.durationMs = max(0, durationMs)
        self.videoStartOffsetMs = videoStartOffsetMs
        self.firstFrameCapturedAtMs = firstFrameCapturedAtMs
        self.calibrationState = calibrationState
        self.calibrationRttMs = calibrationRttMs
        self.width = max(0, width)
        self.height = max(0, height)
        self.fps = max(0, fps)
        self.codec = codec
        self.sizeBytes = max(0, sizeBytes)
        self.sha256 = sha256
        self.transferState = transferState
        self.remotePeerId = remotePeerId
        self.remoteClipId = remoteClipId
        self.lastError = lastError
    }
}

enum ShotCameraSourceError: Error, Equatable, Sendable, LocalizedError {
    case permissionDenied
    case cameraUnavailable(String)
    case alreadyRecording(String)
    case notRecording
    case companionInactive
    case endpointNotConfigured
    case recordingFailed(String)
    case invalidClip(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Camera permission is not authorized."
        case .cameraUnavailable(let detail):
            return detail.isEmpty ? "Camera is unavailable." : detail
        case .alreadyRecording(let clipId):
            return "Camera is already recording clip \(clipId)."
        case .notRecording:
            return "No active recording session."
        case .companionInactive:
            return "Companion camera screen is not active."
        case .endpointNotConfigured:
            return "No remote camera endpoint is selected."
        case .recordingFailed(let detail):
            return detail.isEmpty ? "Video recording failed." : detail
        case .invalidClip(let detail):
            return detail.isEmpty ? "Recorded clip is invalid." : detail
        }
    }
}

// MARK: - Unified ShotCameraSource Protocol

/// Unified camera capture abstraction shared by local iPhone/iPad/USB-C UVC recording,
/// remote `Shot Camera v1` LAN sources (`clip` and `snapshot_bridge`), and Mock synthetic capture.
///
/// Note: Request types (`ShotCameraStartRequest`, `ShotCameraStopRequest`) are imported directly
/// from `HoyiNetwork` so local and remote capture drivers share a single wire-aligned contract.
protocol ShotCameraSource: Sendable {
    func capabilities() async -> ShotCameraCapabilities
    func capturePreviewSnapshot(options: ShotCameraPreviewOptions) async throws -> Data
    func startRecording(request: ShotCameraStartRequest) async throws -> ShotCameraStartAck
    func stopRecording(request: ShotCameraStopRequest) async throws -> ShotCameraCompletedClip
    func cancelRecording(clipId: String) async
}

// MARK: - Cross-Module Calibration Mapping

extension ShotCameraCalibrationState {
    var mediaCalibrationState: ShotMediaCalibrationState {
        switch self {
        case .calibrated:
            return .calibrated
        case .uncalibrated:
            return .uncalibrated
        }
    }
}

extension ShotCameraResolutionPreset {
    var nominalDimensions: (width: Int, height: Int) {
        switch self {
        case .p720:
            return (1280, 720)
        case .p1080:
            return (1920, 1080)
        }
    }
}

// MARK: - Hardened Scratch & Spool Subdirectory Helper (Inside `<sandbox>/shot_media/`)

enum ShotCameraScratchDirectory {
    /// Creates or hardens a dot-prefixed scratch/spool directory strictly inside
    /// `sandbox.shotMediaDirectory` (`0o700`, `isExcludedFromBackup = true`) so it stays
    /// sandbox-isolated, excluded from iCloud/ZIP backups, and ignored by `ShotMediaStore.reconcile`.
    @discardableResult
    static func prepareHardenedSubdirectory(
        at url: URL
    ) throws -> URL {
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutableURL.setResourceValues(values)
        return url
    }
}
