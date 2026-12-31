import Foundation
import HoyiData

/// Wire protocol constants and DTOs for OpenHOYI LAN Full Cross-Device Incremental Sync (`full_sync_v1`).
///
/// Extends the existing `_openhoyi-sync._tcp` host (`BeanShelfSyncServerHost`) backward-compatibly
/// without modifying any of the 9 Android BeanShelf endpoints or the 4 MiB HTTP body limit.
public enum LanFullSyncProtocol {
    /// Capability advertised in `GET /v1/hello` when the host has a `LanFullSyncServerDelegate` attached.
    public static let capabilityFullSyncV1 = "full_sync_v1"

    public static let pathIndex = "/v1/full-sync/index"
    public static let pathDownload = "/v1/full-sync/download"
    public static let pathUpload = "/v1/full-sync/upload"
    public static let pathCommit = "/v1/full-sync/commit"

    public static let allPaths: Set<String> = [
        pathIndex,
        pathDownload,
        pathUpload,
        pathCommit,
    ]

    public static let headerFileSha256 = "X-HOYI-File-SHA256"

    /// Maximum raw bytes per `/v1/full-sync/upload` chunk (`1.5 MiB` raw -> ~2.0 MiB Base64,
    /// comfortably below `HoyiHTTPLimits.beanShelfMaxBodyBytes` = 4 MiB).
    public static let maxUploadChunkBytes = 1_500_000

    // MARK: - Error Codes

    public static let errExtractionActive = "EXTRACTION_ACTIVE"
    public static let errMockForbidden = "MOCK_FORBIDDEN"
    public static let errChecksumMismatch = "CHECKSUM_MISMATCH"
    public static let errFullSyncUnavailable = "FULL_SYNC_UNAVAILABLE"
}

// MARK: - Wire DTOs

public struct LanFullSyncIndexRequest: Codable, Equatable, Sendable {
    public var clientDeviceId: String
    public var syncAppearanceAndWallpaper: Bool

    public init(clientDeviceId: String, syncAppearanceAndWallpaper: Bool = true) {
        self.clientDeviceId = clientDeviceId
        self.syncAppearanceAndWallpaper = syncAppearanceAndWallpaper
    }
}

public struct LanFullSyncIndexResponse: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var deviceId: String
    public var deviceName: String
    public var files: [LanFullSyncFileEntry]

    public init(
        schemaVersion: Int = CloudDriveSyncSpec.schemaVersion,
        deviceId: String,
        deviceName: String,
        files: [LanFullSyncFileEntry]
    ) {
        self.schemaVersion = schemaVersion
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.files = files
    }
}

public struct LanFullSyncDownloadRequest: Codable, Equatable, Sendable {
    public var path: String

    public init(path: String) {
        self.path = path
    }
}

public struct LanFullSyncUploadRequest: Codable, Equatable, Sendable {
    public var uploadId: String
    public var path: String
    public var offset: Int
    public var totalBytes: Int
    public var sha256: String
    public var isFinal: Bool
    public var dataBase64: String

    public init(
        uploadId: String,
        path: String,
        offset: Int,
        totalBytes: Int,
        sha256: String,
        isFinal: Bool,
        dataBase64: String
    ) {
        self.uploadId = uploadId
        self.path = path
        self.offset = offset
        self.totalBytes = totalBytes
        self.sha256 = sha256
        self.isFinal = isFinal
        self.dataBase64 = dataBase64
    }
}

public struct LanFullSyncUploadResponse: Codable, Equatable, Sendable {
    public var uploadId: String
    public var path: String
    public var receivedBytes: Int
    public var committed: Bool

    public init(uploadId: String, path: String, receivedBytes: Int, committed: Bool) {
        self.uploadId = uploadId
        self.path = path
        self.receivedBytes = receivedBytes
        self.committed = committed
    }
}

public struct LanFullSyncCommitRequest: Codable, Equatable, Sendable {
    public var clientDeviceId: String
    public var syncAppearanceAndWallpaper: Bool

    public init(clientDeviceId: String, syncAppearanceAndWallpaper: Bool = true) {
        self.clientDeviceId = clientDeviceId
        self.syncAppearanceAndWallpaper = syncAppearanceAndWallpaper
    }
}

public struct LanFullSyncCommitResponse: Codable, Equatable, Sendable {
    public var summary: CloudDriveSyncSummary

    public init(summary: CloudDriveSyncSummary) {
        self.summary = summary
    }
}

// MARK: - Progress & Run Summary

public struct LanFullSyncProgress: Equatable, Sendable {
    public enum Phase: String, Equatable, Sendable {
        case connecting
        case indexing
        case downloading
        case uploading
        case committing
        case mergingLocal
    }

    public let phase: Phase
    public let completedItems: Int
    public let totalItems: Int

    public init(phase: Phase, completedItems: Int = 0, totalItems: Int = 0) {
        self.phase = phase
        self.completedItems = max(0, completedItems)
        self.totalItems = max(0, totalItems)
    }
}

public struct LanFullSyncRunSummary: Codable, Equatable, Sendable {
    public var filesDownloaded: Int
    public var filesUploaded: Int
    public var bytesDownloaded: Int64
    public var bytesUploaded: Int64
    public var shotsUploaded: Int
    public var shotsDownloaded: Int
    public var localSummary: CloudDriveSyncSummary
    public var hostSummary: CloudDriveSyncSummary
    public var hostDeviceName: String
    public var syncedAtMs: Int64

    public init(
        filesDownloaded: Int = 0,
        filesUploaded: Int = 0,
        bytesDownloaded: Int64 = 0,
        bytesUploaded: Int64 = 0,
        shotsUploaded: Int = 0,
        shotsDownloaded: Int = 0,
        localSummary: CloudDriveSyncSummary = CloudDriveSyncSummary(),
        hostSummary: CloudDriveSyncSummary = CloudDriveSyncSummary(),
        hostDeviceName: String = "",
        syncedAtMs: Int64 = 0
    ) {
        self.filesDownloaded = max(0, filesDownloaded)
        self.filesUploaded = max(0, filesUploaded)
        self.bytesDownloaded = max(0, bytesDownloaded)
        self.bytesUploaded = max(0, bytesUploaded)
        self.shotsUploaded = max(0, shotsUploaded)
        self.shotsDownloaded = max(0, shotsDownloaded)
        self.localSummary = localSummary
        self.hostSummary = hostSummary
        self.hostDeviceName = hostDeviceName
        self.syncedAtMs = max(0, syncedAtMs)
    }
}

// MARK: - Server Delegate & Error Contract

public enum LanFullSyncServerError: Error, Equatable, Sendable {
    case unavailable(String)
    case mockSandboxForbidden
    case extractionActive
    case badRequest(String)
    case notFound(String)
    case payloadTooLarge(String)
    case checksumMismatch(String)
    case internalError(String)
}

public protocol LanFullSyncServerDelegate: Sendable {
    func buildIndex(
        clientId: String,
        request: LanFullSyncIndexRequest
    ) async throws -> LanFullSyncIndexResponse

    func readFile(
        clientId: String,
        relativePath: String
    ) async throws -> (data: Data, sha256: String)

    func receiveUploadChunk(
        clientId: String,
        request: LanFullSyncUploadRequest
    ) async throws -> LanFullSyncUploadResponse

    func commit(
        clientId: String,
        request: LanFullSyncCommitRequest
    ) async throws -> LanFullSyncCommitResponse

    func resetTransientUploads() async
}
