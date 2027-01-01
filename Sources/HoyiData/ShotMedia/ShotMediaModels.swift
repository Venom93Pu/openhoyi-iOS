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

    public var effectiveVideoStartOffsetMs: Int64 {
        videoStartOffsetMs + manualOffsetAdjustMs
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
        lastError: String? = nil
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
