import Foundation

/// Capture source classification persisted alongside each shot media clip.
public enum ShotCameraSourceKind: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case localCamera = "local_camera"
    case externalUVC = "external_uvc"
    case iphoneCompanion = "iphone_companion"
    case openCamera = "open_camera"
    case openCameraSnapshotBridge = "open_camera_snapshot_bridge"
    case mock = "mock"
}

/// Timeline alignment accuracy between video frames and extraction telemetry `elapsedMs`.
public enum ShotMediaCalibrationState: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case calibrated
    case uncalibrated
}

/// Records how the current timeline alignment offset was established (backward-compatible optional metadata).
public enum ShotMediaAlignmentMethod: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case hardware
    case visualAuto = "visual_auto"
    case anchor
    case manual
}

/// Local readiness / remote transfer lifecycle for a shot's video clip.
public enum ShotMediaTransferState: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case ready
    case pendingDownload = "pending_download"
    case failed
}

/// Rolling cache bounds enforced by `ShotMediaStore`.
public struct ShotMediaQuota: Codable, Equatable, Hashable, Sendable {
    public static let defaultMaxClipCount = 30
    public static let defaultMaxTotalBytes: Int64 = 1_073_741_824 // 1 GiB

    public static let `default` = ShotMediaQuota(
        maxClipCount: defaultMaxClipCount,
        maxTotalBytes: defaultMaxTotalBytes
    )

    public var maxClipCount: Int
    public var maxTotalBytes: Int64

    public init(
        maxClipCount: Int = defaultMaxClipCount,
        maxTotalBytes: Int64 = defaultMaxTotalBytes
    ) {
        self.maxClipCount = max(0, maxClipCount)
        self.maxTotalBytes = max(0, maxTotalBytes)
    }
}

/// Metadata persisted atomically at `<sandbox>/shot_media/<shotId>.media.json`.
public struct ShotMediaRecord: Codable, Equatable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public let schemaVersion: Int
    public let shotId: String
    public let clipId: String
    public let sourceKind: ShotCameraSourceKind
    public let sourceDisplayName: String
    public let createdAtMs: Int64
    public let durationMs: Int64
    public let videoStartOffsetMs: Int64
    public var manualOffsetAdjustMs: Int64
    public var calibrationState: ShotMediaCalibrationState
    public let calibrationRttMs: Int?
    public let width: Int
    public let height: Int
    public let fps: Double
    public var sizeBytes: Int64
    public var sha256: String
    public var pinned: Bool
    public var transferState: ShotMediaTransferState
    public var remotePeerId: String?
    public var remoteClipId: String?
    public var lastError: String?
    /// Non-destructive clockwise display rotation in degrees (`0`, `90`, `180`, or `270`).
    /// Legacy `.media.json` files omitting this key decode cleanly to `0`.
    public var displayRotationDegrees: Int
    /// How the current timeline alignment was derived (`nil` for legacy records).
    public var alignmentMethod: ShotMediaAlignmentMethod?
    /// Normalized cross-correlation score (`0...1`) when aligned via `ShotVideoAutoAligner`.
    public var autoAlignConfidence: Double?

    public var effectiveVideoStartOffsetMs: Int64 {
        videoStartOffsetMs + manualOffsetAdjustMs
    }

    public var effectiveDisplayDimensions: (width: Int, height: Int) {
        let normalized = Self.normalizedDisplayRotationDegrees(displayRotationDegrees)
        if normalized == 90 || normalized == 270 {
            return (height, width)
        }
        return (width, height)
    }

    public static func normalizedDisplayRotationDegrees(_ rawDegrees: Int) -> Int {
        let mod = ((rawDegrees % 360) + 360) % 360
        let snapped = Int((Double(mod) / 90.0).rounded()) * 90 % 360
        return snapped
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case shotId
        case clipId
        case sourceKind
        case sourceDisplayName
        case createdAtMs
        case durationMs
        case videoStartOffsetMs
        case manualOffsetAdjustMs
        case calibrationState
        case calibrationRttMs
        case width
        case height
        case fps
        case sizeBytes
        case sha256
        case pinned
        case transferState
        case remotePeerId
        case remoteClipId
        case lastError
        case displayRotationDegrees
        case alignmentMethod
        case autoAlignConfidence
    }

    public init(
        schemaVersion: Int = currentSchemaVersion,
        shotId: String,
        clipId: String,
        sourceKind: ShotCameraSourceKind,
        sourceDisplayName: String,
        createdAtMs: Int64,
        durationMs: Int64,
        videoStartOffsetMs: Int64,
        manualOffsetAdjustMs: Int64 = 0,
        calibrationState: ShotMediaCalibrationState = .calibrated,
        calibrationRttMs: Int? = nil,
        width: Int,
        height: Int,
        fps: Double,
        sizeBytes: Int64,
        sha256: String,
        pinned: Bool = false,
        transferState: ShotMediaTransferState = .ready,
        remotePeerId: String? = nil,
        remoteClipId: String? = nil,
        lastError: String? = nil,
        displayRotationDegrees: Int = 0,
        alignmentMethod: ShotMediaAlignmentMethod? = nil,
        autoAlignConfidence: Double? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.shotId = shotId
        self.clipId = clipId
        self.sourceKind = sourceKind
        self.sourceDisplayName = sourceDisplayName
        self.createdAtMs = createdAtMs
        self.durationMs = max(0, durationMs)
        self.videoStartOffsetMs = videoStartOffsetMs
        self.manualOffsetAdjustMs = manualOffsetAdjustMs
        self.calibrationState = calibrationState
        self.calibrationRttMs = calibrationRttMs
        self.width = max(0, width)
        self.height = max(0, height)
        self.fps = max(0, fps)
        self.sizeBytes = max(0, sizeBytes)
        self.sha256 = sha256
        self.pinned = pinned
        self.transferState = transferState
        self.remotePeerId = remotePeerId
        self.remoteClipId = remoteClipId
        self.lastError = lastError
        self.displayRotationDegrees = Self.normalizedDisplayRotationDegrees(displayRotationDegrees)
        self.alignmentMethod = alignmentMethod
        self.autoAlignConfidence = autoAlignConfidence.map { min(1.0, max(0.0, $0)) }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        self.shotId = try c.decode(String.self, forKey: .shotId)
        self.clipId = try c.decode(String.self, forKey: .clipId)
        self.sourceKind = try c.decode(ShotCameraSourceKind.self, forKey: .sourceKind)
        self.sourceDisplayName = try c.decode(String.self, forKey: .sourceDisplayName)
        self.createdAtMs = try c.decode(Int64.self, forKey: .createdAtMs)
        self.durationMs = max(0, try c.decode(Int64.self, forKey: .durationMs))
        self.videoStartOffsetMs = try c.decode(Int64.self, forKey: .videoStartOffsetMs)
        self.manualOffsetAdjustMs = try c.decodeIfPresent(Int64.self, forKey: .manualOffsetAdjustMs) ?? 0
        self.calibrationState = try c.decodeIfPresent(ShotMediaCalibrationState.self, forKey: .calibrationState) ?? .calibrated
        self.calibrationRttMs = try c.decodeIfPresent(Int.self, forKey: .calibrationRttMs)
        self.width = max(0, try c.decode(Int.self, forKey: .width))
        self.height = max(0, try c.decode(Int.self, forKey: .height))
        self.fps = max(0, try c.decode(Double.self, forKey: .fps))
        self.sizeBytes = max(0, try c.decode(Int64.self, forKey: .sizeBytes))
        self.sha256 = try c.decode(String.self, forKey: .sha256)
        self.pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        self.transferState = try c.decodeIfPresent(ShotMediaTransferState.self, forKey: .transferState) ?? .ready
        self.remotePeerId = try c.decodeIfPresent(String.self, forKey: .remotePeerId)
        self.remoteClipId = try c.decodeIfPresent(String.self, forKey: .remoteClipId)
        self.lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
        let rawRotation = try c.decodeIfPresent(Int.self, forKey: .displayRotationDegrees) ?? 0
        self.displayRotationDegrees = Self.normalizedDisplayRotationDegrees(rawRotation)
        self.alignmentMethod = try c.decodeIfPresent(ShotMediaAlignmentMethod.self, forKey: .alignmentMethod)
        self.autoAlignConfidence = try c.decodeIfPresent(Double.self, forKey: .autoAlignConfidence)
            .map { min(1.0, max(0.0, $0)) }
    }
}

/// Pure-value state machine managing horizon-level capture rotation locking across preview,
/// active `AVAssetWriter` recording (where pixel buffer dimensions must stay frozen), and stop/cancel.
public struct ShotCameraRotationLockPolicy: Equatable, Sendable {
    public private(set) var isRecording: Bool
    public private(set) var appliedCaptureAngle: Double
    public private(set) var pendingCaptureAngle: Double?

    public init(initialCaptureAngle: Double = 90) {
        self.isRecording = false
        self.appliedCaptureAngle = Self.normalizedQuarterTurn(initialCaptureAngle)
        self.pendingCaptureAngle = nil
    }

    public static func normalizedQuarterTurn(_ angle: Double) -> Double {
        guard angle.isFinite else { return 90 }
        let mod = angle.truncatingRemainder(dividingBy: 360)
        let positive = mod < 0 ? mod + 360 : mod
        let snapped = (positive / 90.0).rounded() * 90.0
        return snapped >= 360 ? 0 : snapped
    }

    /// Fallback capture rotation angle when `AVCaptureDevice.RotationCoordinator` is unavailable
    /// (`UIInterfaceOrientation` raw values: portrait=1, portraitUpsideDown=2, landscapeLeft=3, landscapeRight=4).
    public static func fallbackCaptureAngle(interfaceOrientationRaw: Int, isExternalUVC: Bool) -> Double {
        if isExternalUVC {
            return 0
        }
        switch interfaceOrientationRaw {
        case 4: // UIInterfaceOrientation.landscapeRight (native rear-sensor landscape)
            return 0
        case 3: // UIInterfaceOrientation.landscapeLeft
            return 180
        case 2: // UIInterfaceOrientation.portraitUpsideDown
            return 270
        default: // portrait or unknown
            return 90
        }
    }

    /// Records a newly observed horizon-level capture angle.
    /// Returns the angle to apply immediately when idle, or `nil` while recording is locked.
    @discardableResult
    public mutating func updateObservedHorizonAngle(_ angle: Double) -> Double? {
        let normalized = Self.normalizedQuarterTurn(angle)
        if isRecording {
            pendingCaptureAngle = normalized
            return nil
        }
        appliedCaptureAngle = normalized
        pendingCaptureAngle = nil
        return normalized
    }

    /// Locks capture rotation for a new recording session and returns the frozen angle to apply
    /// before `AVAssetWriter` opens its first video sample buffer.
    public mutating func beginRecording(currentObservedAngle: Double?) -> Double {
        if let currentObservedAngle {
            appliedCaptureAngle = Self.normalizedQuarterTurn(currentObservedAngle)
        }
        isRecording = true
        pendingCaptureAngle = nil
        return appliedCaptureAngle
    }

    /// Unlocks capture rotation after `stopRecording` or `cancelRecording`.
    /// Returns the deferred angle to apply if device orientation changed mid-recording.
    @discardableResult
    public mutating func endRecording() -> Double? {
        isRecording = false
        guard let pending = pendingCaptureAngle else { return nil }
        pendingCaptureAngle = nil
        if pending != appliedCaptureAngle {
            appliedCaptureAngle = pending
            return pending
        }
        return nil
    }
}

/// Summary of current local disk usage under `<sandbox>/shot_media/`.
public struct ShotMediaStorageUsage: Equatable, Hashable, Sendable {
    public let totalClipCount: Int
    public let readyClipCount: Int
    public let pendingClipCount: Int
    public let pinnedClipCount: Int
    public let totalBytes: Int64
    public let pinnedBytes: Int64
    public let unpinnedBytes: Int64
    public let quota: ShotMediaQuota

    public init(
        totalClipCount: Int,
        readyClipCount: Int,
        pendingClipCount: Int,
        pinnedClipCount: Int,
        totalBytes: Int64,
        pinnedBytes: Int64,
        unpinnedBytes: Int64,
        quota: ShotMediaQuota
    ) {
        self.totalClipCount = totalClipCount
        self.readyClipCount = readyClipCount
        self.pendingClipCount = pendingClipCount
        self.pinnedClipCount = pinnedClipCount
        self.totalBytes = totalBytes
        self.pinnedBytes = pinnedBytes
        self.unpinnedBytes = unpinnedBytes
        self.quota = quota
    }
}

/// Errors thrown by `ShotMediaStore`.
public enum ShotMediaStoreError: Error, Equatable, Sendable {
    case invalidShotId(String)
    case notFound(String)
    case pinBudgetExceeded
    case symlinkDetected(String)
    case invalidSourceFile(String)
    case ioFailed(String)
}
