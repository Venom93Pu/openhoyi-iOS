import CryptoKit
import Foundation
import HoyiProtocol
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Ubiquitous `.icloud` Placeholder Download Driver

public protocol CloudDriveUbiquitousDriver: Sendable {
    func isDownloaded(at logicalURL: URL) -> Bool
    func startDownloading(at logicalURL: URL) throws
}

public struct LiveCloudDriveUbiquitousDriver: CloudDriveUbiquitousDriver {
    public init() {}

    public func isDownloaded(at logicalURL: URL) -> Bool {
        var checkURL = logicalURL
        checkURL.removeAllCachedResourceValues()
        guard let values = try? checkURL.resourceValues(
            forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .ubiquitousItemDownloadingStatusKey]
        ) else {
            return false
        }
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
            return false
        }
        #if canImport(Darwin)
        if let status = values.ubiquitousItemDownloadingStatus {
            return status == .current || status == .downloaded
        }
        #endif
        return true
    }

    public func startDownloading(at logicalURL: URL) throws {
        #if canImport(Darwin)
        try FileManager.default.startDownloadingUbiquitousItem(at: logicalURL)
        #endif
    }
}

public enum CloudDrivePlaceholderCodec {
    /// Returns the logical filename if `entryName` is an iCloud Drive evicted placeholder
    /// (`".<logicalName>.icloud"`), or `nil` otherwise.
    public static func logicalNameFromICloudPlaceholder(_ entryName: String) -> String? {
        guard entryName.hasPrefix("."),
              entryName.hasSuffix(".icloud"),
              entryName.count > 8 else {
            return nil
        }
        let inner = String(entryName.dropFirst(1).dropLast(".icloud".count))
        guard CloudDriveSyncSpec.isSafePathComponent(inner), !inner.hasPrefix(".") else {
            return nil
        }
        return inner
    }

    public static func placeholderURL(for logicalURL: URL) -> URL {
        logicalURL.deletingLastPathComponent()
            .appendingPathComponent(".\(logicalURL.lastPathComponent).icloud")
    }
}

// MARK: - Coordinated Filesystem Helper (NSFileCoordinator + Symlink Guard)

internal enum CloudDriveCoordinatedFS {
    enum ReadOutcome: Sendable {
        case data(Data)
        case missing
        case pendingDownload
    }

    struct DirectoryEntry: Sendable {
        let logicalName: String
        let logicalURL: URL
        let isPlaceholder: Bool
    }

    static func rejectSymlinkIfPresent(at url: URL) throws {
        var checkURL = url
        checkURL.removeAllCachedResourceValues()
        if let vals = try? checkURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
           vals.isSymbolicLink == true {
            throw CloudDriveSyncError.symlinkDetected(url.lastPathComponent)
        }
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw CloudDriveSyncError.symlinkDetected(url.lastPathComponent)
        }
    }

    static func ensureDirectory(at url: URL) throws {
        let standardized = url.standardizedFileURL
        var coordinatorError: NSError?
        var fsError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: standardized, options: .forMerging, error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: standardized)
                try rejectSymlinkIfPresent(at: coordinatedURL)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                if let vals = try? checkURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    if vals.isSymbolicLink == true {
                        throw CloudDriveSyncError.symlinkDetected(coordinatedURL.lastPathComponent)
                    }
                    if vals.isDirectory == true {
                        return
                    }
                    throw CloudDriveSyncError.notADirectory(coordinatedURL.lastPathComponent)
                }
                try FileManager.default.createDirectory(
                    at: coordinatedURL,
                    withIntermediateDirectories: true
                )
            } catch {
                fsError = error
            }
        }
        if let coordinatorError { throw mapIOError(coordinatorError) }
        if let fsError { throw mapIOError(fsError) }
    }

    static func listLogicalEntries(in directoryURL: URL) throws -> [DirectoryEntry] {
        let standardized = directoryURL.standardizedFileURL
        var coordinatorError: NSError?
        var readError: Error?
        var rawNames: [String] = []
        var missingDir = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: standardized, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: standardized)
                try rejectSymlinkIfPresent(at: coordinatedURL)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                let vals = try checkURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals.isSymbolicLink == true {
                    throw CloudDriveSyncError.symlinkDetected(coordinatedURL.lastPathComponent)
                }
                guard vals.isDirectory == true else {
                    throw CloudDriveSyncError.notADirectory(coordinatedURL.lastPathComponent)
                }
                let childURLs = try FileManager.default.contentsOfDirectory(
                    at: coordinatedURL,
                    includingPropertiesForKeys: [.isSymbolicLinkKey]
                )
                rawNames = childURLs.map(\.lastPathComponent)
            } catch {
                let nsErr = error as NSError
                let isMissing = (nsErr.domain == NSCocoaErrorDomain && (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError))
                    || (nsErr.domain == NSPOSIXErrorDomain && Int32(nsErr.code) == ENOENT)
                if isMissing {
                    missingDir = true
                } else {
                    readError = error
                }
            }
        }
        if let coordinatorError {
            let nsErr = coordinatorError
            if nsErr.domain == NSCocoaErrorDomain && (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError) {
                return []
            }
            throw mapIOError(coordinatorError)
        }
        if missingDir { return [] }
        if let readError { throw mapIOError(readError) }

        var byLogicalName: [String: DirectoryEntry] = [:]
        for rawName in rawNames {
            if let logical = CloudDrivePlaceholderCodec.logicalNameFromICloudPlaceholder(rawName) {
                let candidateURL = standardized.appendingPathComponent(logical)
                let placeholderURL = standardized.appendingPathComponent(rawName)
                try rejectSymlinkIfPresent(at: placeholderURL)
                try rejectSymlinkIfPresent(at: candidateURL)
                if byLogicalName[logical] == nil {
                    byLogicalName[logical] = DirectoryEntry(
                        logicalName: logical,
                        logicalURL: candidateURL,
                        isPlaceholder: true
                    )
                }
            } else if !rawName.hasPrefix(".") && CloudDriveSyncSpec.isSafePathComponent(rawName) {
                let candidateURL = standardized.appendingPathComponent(rawName)
                try rejectSymlinkIfPresent(at: candidateURL)
                byLogicalName[rawName] = DirectoryEntry(
                    logicalName: rawName,
                    logicalURL: candidateURL,
                    isPlaceholder: false
                )
            }
        }
        return byLogicalName.values.sorted { $0.logicalName < $1.logicalName }
    }

    static func fileExistsOrPlaceholder(at logicalURL: URL) throws -> Bool {
        try rejectSymlinkIfPresent(at: logicalURL)
        let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: logicalURL)
        try rejectSymlinkIfPresent(at: placeholder)
        var st = stat()
        if lstat(logicalURL.path, &st) == 0 {
            return (st.st_mode & S_IFMT) == S_IFREG
        }
        if lstat(placeholder.path, &st) == 0 {
            return (st.st_mode & S_IFMT) == S_IFREG
        }
        return false
    }

    static func readCoordinated(
        at logicalURL: URL,
        maxBytes: Int,
        driver: any CloudDriveUbiquitousDriver,
        timeoutSeconds: TimeInterval
    ) async throws -> ReadOutcome {
        let standardized = logicalURL.standardizedFileURL
        try rejectSymlinkIfPresent(at: standardized)
        let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: standardized)
        try rejectSymlinkIfPresent(at: placeholder)

        let hasRegular = regularFileExistsNoFollow(at: standardized)
        let hasPlaceholder = regularFileExistsNoFollow(at: placeholder)
        if !hasRegular && !hasPlaceholder {
            return .missing
        }

        let materialized = try await ensureDownloaded(
            logicalURL: standardized,
            driver: driver,
            timeoutSeconds: timeoutSeconds
        )
        guard materialized else {
            return .pendingDownload
        }

        var coordinatorError: NSError?
        var readError: Error?
        var payload: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: standardized, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: standardized)
                try rejectSymlinkIfPresent(at: coordinatedURL)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                let vals = try checkURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals.isSymbolicLink == true {
                    throw CloudDriveSyncError.symlinkDetected(coordinatedURL.lastPathComponent)
                }
                guard vals.isRegularFile == true else {
                    throw CloudDriveSyncError.corruptedPayload("\(coordinatedURL.lastPathComponent) is not a regular file")
                }
                if let size = vals.fileSize, size > maxBytes {
                    throw CloudDriveSyncError.corruptedPayload("\(coordinatedURL.lastPathComponent) exceeds size limit")
                }
                let data = try Data(contentsOf: coordinatedURL)
                guard data.count <= maxBytes else {
                    throw CloudDriveSyncError.corruptedPayload("\(coordinatedURL.lastPathComponent) exceeds size limit")
                }
                payload = data
            } catch {
                let nsErr = error as NSError
                let isMissing = (nsErr.domain == NSCocoaErrorDomain && (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError))
                    || (nsErr.domain == NSPOSIXErrorDomain && Int32(nsErr.code) == ENOENT)
                if !isMissing {
                    readError = mapIOError(error)
                }
            }
        }
        if let coordinatorError { throw mapIOError(coordinatorError) }
        if let readError { throw readError }
        guard let payload else { return .missing }
        return .data(payload)
    }

    static func writeCoordinatedAtomic(data: Data, to destinationURL: URL) throws {
        let standardized = destinationURL.standardizedFileURL
        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: standardized, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: standardized.deletingLastPathComponent())
                try rejectSymlinkIfPresent(at: standardized)
                try rejectSymlinkIfPresent(at: coordinatedURL.deletingLastPathComponent())
                try rejectSymlinkIfPresent(at: coordinatedURL)
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinatorError { throw mapIOError(coordinatorError) }
        if let writeError { throw mapIOError(writeError) }
    }

    static func ensureDownloaded(
        logicalURL: URL,
        driver: any CloudDriveUbiquitousDriver,
        timeoutSeconds: TimeInterval
    ) async throws -> Bool {
        try rejectSymlinkIfPresent(at: logicalURL)
        if driver.isDownloaded(at: logicalURL) {
            return true
        }
        do {
            try driver.startDownloading(at: logicalURL)
        } catch {
            // Even if startDownloading throws on a non-ubiquitous test stub or transient network issue,
            // fall through to a brief readiness check and degrade gracefully if still unavailable.
            if driver.isDownloaded(at: logicalURL) {
                return true
            }
        }

        let boundedTimeout = max(0.0, timeoutSeconds)
        let deadline = Date().addingTimeInterval(boundedTimeout)
        var sleepNs: UInt64 = 30_000_000 // 30ms initial poll
        while Date() < deadline {
            if driver.isDownloaded(at: logicalURL) {
                try rejectSymlinkIfPresent(at: logicalURL)
                return true
            }
            try? await Task.sleep(nanoseconds: sleepNs)
            sleepNs = min(sleepNs * 2, 250_000_000)
        }
        return driver.isDownloaded(at: logicalURL)
    }

    static func readRegularFileNoFollow(at url: URL, maxBytes: Int) throws -> Data? {
        try rejectSymlinkIfPresent(at: url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT { return nil }
            if err == ELOOP { throw CloudDriveSyncError.symlinkDetected(url.lastPathComponent) }
            throw mapIOError(NSError(domain: NSPOSIXErrorDomain, code: Int(err)))
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw CloudDriveSyncError.ioError("fstat failed on \(url.lastPathComponent)")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw CloudDriveSyncError.corruptedPayload("\(url.lastPathComponent) is not a regular file")
        }
        guard st.st_size >= 0 && Int64(st.st_size) <= Int64(maxBytes) else {
            throw CloudDriveSyncError.corruptedPayload("\(url.lastPathComponent) exceeds size limit")
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                guard data.count + count <= maxBytes else {
                    throw CloudDriveSyncError.corruptedPayload("\(url.lastPathComponent) grew past size limit")
                }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw mapIOError(NSError(domain: NSPOSIXErrorDomain, code: Int(errno)))
            }
        }
    }

    static func regularFileExistsNoFollow(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func mapIOError(_ error: Error) -> CloudDriveSyncError {
        if let syncErr = error as? CloudDriveSyncError {
            return syncErr
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileReadNoPermissionError,
                 NSFileWriteNoPermissionError,
                 NSFileWriteVolumeReadOnlyError:
                return .permissionLost(nsError.localizedDescription)
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EPERM, EACCES, EROFS:
                return .permissionLost(nsError.localizedDescription)
            case ELOOP:
                return .symlinkDetected(nsError.localizedDescription)
            default:
                break
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return mapIOError(underlying)
        }
        return .ioError(nsError.localizedDescription)
    }
}

// MARK: - Cloud Drive Incremental Sync Engine

/// Full bidirectional incremental sync orchestrator for a user-authorized iCloud Drive folder.
///
/// Guarantees:
/// - Strictly refuses `AppRuntimeMode.mock` (`mock-sandbox/` can never read/write sync folder).
/// - Strictly refuses sync while an extraction is active or unsettled.
/// - Per-device write isolation (`devices/<deviceId>/*.json`) eliminates iCloud conflict copies.
/// - Immutable per-shot shards (`shots/<shotId>.json` + `shots/<shotId>.tsv`) & content-addressed
///   wallpapers (`assets/bg-<sha256>.jpg`).
/// - Rejects symlinks and path traversal across both local sandbox and remote sync folder.
/// - Automatically triggers `.icloud` placeholder downloads with bounded timeout and graceful degradation.
/// - Plaintext structured JSON (`schemaVersion = 1`) excluding all secrets & local BLE UUIDs.
public actor CloudDriveSyncEngine {
    public let sandbox: StorageSandbox
    public let deviceId: String
    private let ubiquitousDriver: any CloudDriveUbiquitousDriver
    private let downloadTimeoutSeconds: TimeInterval
    private let nowMs: @Sendable () -> Int64
    private let aiBridge: (any CloudDriveAiSyncBridge)?

    private var localStateDirectoryURL: URL {
        sandbox.rootDirectory.appendingPathComponent(CloudDriveSyncSpec.localSyncStateDirectoryName, isDirectory: true)
    }

    private var localStateFileURL: URL {
        localStateDirectoryURL.appendingPathComponent(CloudDriveSyncSpec.localSyncStateFileName)
    }

    public init(
        sandbox: StorageSandbox,
        deviceId: String,
        aiBridge: (any CloudDriveAiSyncBridge)? = nil,
        ubiquitousDriver: any CloudDriveUbiquitousDriver = LiveCloudDriveUbiquitousDriver(),
        downloadTimeoutSeconds: TimeInterval = CloudDriveSyncSpec.defaultDownloadTimeoutSeconds,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.sandbox = sandbox
        self.deviceId = deviceId
        self.aiBridge = aiBridge
        self.ubiquitousDriver = ubiquitousDriver
        self.downloadTimeoutSeconds = max(0.05, downloadTimeoutSeconds)
        self.nowMs = nowMs
    }

    /// Publishes this device's latest local snapshot (`devices/<deviceId>/*.json`, immutable `shots/`,
    /// and optional content-addressed wallpaper under `assets/`) into `syncRootURL` without merging
    /// peer files or mutating local stores/sync baselines.
    ///
    /// Used by LAN Full Cross-Device Sync so either peer can materialize an up-to-date local mirror
    /// before diffing manifests and exchanging deltas over HTTP.
    @discardableResult
    public func publishLocalSnapshot(
        to syncRootURL: URL,
        syncAppearanceAndWallpaper: Bool,
        isExtractionActive: @Sendable () -> Bool = { false },
        transportMode: CloudSyncTransportMode = .folderBookmark
    ) async throws -> Int {
        let published = try await publishLocalSnapshotInternal(
            syncRootURL: syncRootURL,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
            isExtractionActive: isExtractionActive,
            transportMode: transportMode
        )
        return published.shotsUploaded
    }

    private struct PublishedLocalSnapshot: Sendable {
        let rootURL: URL
        let shotsDir: URL
        let devicesDir: URL
        let assetsDir: URL
        let syncTimestampMs: Int64
        let localState: CloudDriveSyncLocalState
        let localSnapshot: LocalSnapshot
        let shotsUploaded: Int
        let wallpaperSynced: Bool
        let ownAiPayload: Data?
    }

    private func publishLocalSnapshotInternal(
        syncRootURL: URL,
        syncAppearanceAndWallpaper: Bool,
        isExtractionActive: @Sendable () -> Bool,
        transportMode: CloudSyncTransportMode
    ) async throws -> PublishedLocalSnapshot {
        guard sandbox.mode == .live else {
            throw CloudDriveSyncError.mockSandboxForbidden
        }
        guard CloudDriveSyncSpec.isValidDeviceId(deviceId) else {
            throw CloudDriveSyncError.invalidDeviceId(deviceId)
        }
        guard !isExtractionActive() else {
            throw CloudDriveSyncError.extractionActive
        }

        let excludeCoffeeHubDomains = transportMode.defersSharedDomainsToCoffeeHub
        let rootURL = syncRootURL.standardizedFileURL
        try validateSyncRootDirectory(at: rootURL)
        try sandbox.prepareDirectories()
        try ensurePrivateLocalSyncStateDirectory()

        let shotsDir = rootURL.appendingPathComponent(CloudDriveSyncSpec.shotsDirectoryName, isDirectory: true)
        let devicesDir = rootURL.appendingPathComponent(CloudDriveSyncSpec.devicesDirectoryName, isDirectory: true)
        let assetsDir = rootURL.appendingPathComponent(CloudDriveSyncSpec.assetsDirectoryName, isDirectory: true)
        let ownDeviceDir = devicesDir.appendingPathComponent(deviceId, isDirectory: true)

        try CloudDriveCoordinatedFS.ensureDirectory(at: shotsDir)
        try CloudDriveCoordinatedFS.ensureDirectory(at: devicesDir)
        try CloudDriveCoordinatedFS.ensureDirectory(at: assetsDir)
        try CloudDriveCoordinatedFS.ensureDirectory(at: ownDeviceDir)

        let syncTimestampMs = max(0, nowMs())
        var localState = try loadLocalState()

        // 1. Capture local stores and update local change timestamps / tombstones against baseline.
        let localSnapshot = try await captureLocalSnapshot(
            localState: &localState,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
            excludeCoffeeHubDomains: excludeCoffeeHubDomains,
            nowMs: syncTimestampMs
        )

        guard !isExtractionActive() else {
            throw CloudDriveSyncError.extractionActive
        }

        // 2. Publish immutable shot shards, content-addressed wallpaper, and this device's JSON files.
        var shotsUploaded = 0
        for (shotId, shardBundle) in localSnapshot.settledShots {
            guard localState.shotTombstones[shotId] == nil else { continue }
            let jsonURL = shotsDir.appendingPathComponent("\(shotId).json")
            let tsvURL = shotsDir.appendingPathComponent("\(shotId).tsv")

            if let tsvBytes = shardBundle.rawSampleTSV,
               !(try CloudDriveCoordinatedFS.fileExistsOrPlaceholder(at: tsvURL)) {
                try CloudDriveCoordinatedFS.writeCoordinatedAtomic(data: tsvBytes, to: tsvURL)
            }
            if !(try CloudDriveCoordinatedFS.fileExistsOrPlaceholder(at: jsonURL)) {
                let encoded = try Self.encodePrettyJSON(shardBundle.shard)
                try CloudDriveCoordinatedFS.writeCoordinatedAtomic(data: encoded, to: jsonURL)
                shotsUploaded += 1
            }
        }

        var wallpaperSynced = false
        if syncAppearanceAndWallpaper,
           let wallpaperRef = localSnapshot.localWallpaperRef,
           let wallpaperBytes = localSnapshot.localWallpaperBytes {
            let assetName = try CloudDriveSyncSpec.wallpaperAssetFileName(sha256: wallpaperRef.sha256)
            let assetURL = assetsDir.appendingPathComponent(assetName)
            if !(try CloudDriveCoordinatedFS.fileExistsOrPlaceholder(at: assetURL)) {
                try CloudDriveCoordinatedFS.writeCoordinatedAtomic(data: wallpaperBytes, to: assetURL)
                wallpaperSynced = true
            }
        }

        try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
            data: try Self.encodePrettyJSON(localSnapshot.curvesDoc),
            to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.curvesFileName)
        )
        try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
            data: try Self.encodePrettyJSON(localSnapshot.sequencesDoc),
            to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.sequencesFileName)
        )
        if !excludeCoffeeHubDomains {
            try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
                data: try Self.encodePrettyJSON(localSnapshot.journalDoc),
                to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.journalFileName)
            )
            try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
                data: try Self.encodePrettyJSON(localSnapshot.shotReviewsDoc),
                to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.shotReviewsFileName)
            )
            try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
                data: try Self.encodePrettyJSON(localSnapshot.beansDoc),
                to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.beansFileName)
            )
        }
        try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
            data: try Self.encodePrettyJSON(localSnapshot.prefsDoc),
            to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.prefsFileName)
        )
        try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
            data: try Self.encodePrettyJSON(localSnapshot.aiReportsDoc),
            to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.aiReportsFileName)
        )

        var ownAiPayload: Data?
        if let aiBridge {
            ownAiPayload = try await aiBridge.exportLocalPortablePayload(
                deviceId: deviceId,
                nowMs: syncTimestampMs,
                excludeProviderProfiles: excludeCoffeeHubDomains
            )
            if let ownAiPayload {
                try CloudDriveCoordinatedFS.writeCoordinatedAtomic(
                    data: ownAiPayload,
                    to: ownDeviceDir.appendingPathComponent(CloudDriveSyncSpec.aiSessionsFileName)
                )
            }
        }

        return PublishedLocalSnapshot(
            rootURL: rootURL,
            shotsDir: shotsDir,
            devicesDir: devicesDir,
            assetsDir: assetsDir,
            syncTimestampMs: syncTimestampMs,
            localState: localState,
            localSnapshot: localSnapshot,
            shotsUploaded: shotsUploaded,
            wallpaperSynced: wallpaperSynced,
            ownAiPayload: ownAiPayload
        )
    }

    /// Executes one full bidirectional incremental sync pass against `syncRootURL`.
    ///
    /// - Parameters:
    ///   - syncRootURL: Root directory (`openhoyi/v1/` in `.nativePrivateUbiquity` mode, or user-selected folder in `.folderBookmark` mode).
    ///   - syncAppearanceAndWallpaper: Whether to sync appearance/wallpaper preferences and wallpaper JPEG assets.
    ///   - isExtractionActive: Closure returning `true` while an extraction is active or awaiting drip-settle (`isShotActiveOrUnsettled`).
    ///   - transportMode: `.folderBookmark` (default, full domains) or `.nativePrivateUbiquity` (OpenHOYI-exclusive domains only, deferring the 4 shared domains to `coffee-hub/v1/`).
    ///   - externalShotTombstones: Optional brew deletion tombstones from `coffee-hub/v1/brew_overlays.json` to prevent resurrecting deleted shots from `shots/`.
    public func synchronize(
        syncRootURL: URL,
        syncAppearanceAndWallpaper: Bool,
        isExtractionActive: @Sendable () -> Bool = { false },
        transportMode: CloudSyncTransportMode = .folderBookmark,
        externalShotTombstones: [SyncTombstone] = []
    ) async throws -> CloudDriveSyncSummary {
        let excludeCoffeeHubDomains = transportMode.defersSharedDomainsToCoffeeHub
        let published = try await publishLocalSnapshotInternal(
            syncRootURL: syncRootURL,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
            isExtractionActive: isExtractionActive,
            transportMode: transportMode
        )
        let shotsDir = published.shotsDir
        let devicesDir = published.devicesDir
        let assetsDir = published.assetsDir
        let syncTimestampMs = published.syncTimestampMs
        let localState = published.localState
        let localSnapshot = published.localSnapshot
        let shotsUploaded = published.shotsUploaded
        var wallpaperSynced = published.wallpaperSynced
        let ownAiPayload = published.ownAiPayload

        // 3. Collect all device documents (self + peers) and shot shards with `.icloud` auto-download.
        var pendingCloudDownloads = 0
        let deviceEntries = try CloudDriveCoordinatedFS.listLogicalEntries(in: devicesDir)
        var validDeviceDirs: [(id: String, url: URL)] = []
        for entry in deviceEntries {
            guard CloudDriveSyncSpec.isValidDeviceId(entry.logicalName) else { continue }
            var checkURL = entry.logicalURL
            checkURL.removeAllCachedResourceValues()
            if let vals = try? checkURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                if vals.isSymbolicLink == true {
                    throw CloudDriveSyncError.symlinkDetected(entry.logicalName)
                }
                if vals.isDirectory == true {
                    validDeviceDirs.append((entry.logicalName, entry.logicalURL))
                }
            }
            if validDeviceDirs.count >= CloudDriveSyncSpec.maxDeviceDirectories {
                break
            }
        }
        let peerDeviceCount = validDeviceDirs.filter { $0.id != deviceId }.count

        var allCurvesDocs: [SyncedCurvesDeviceDocument] = [localSnapshot.curvesDoc]
        var allSequencesDocs: [SyncedSequencesDeviceDocument] = [localSnapshot.sequencesDoc]
        var allJournalDocs: [SyncedJournalDeviceDocument] = [localSnapshot.journalDoc]
        var allShotReviewDocs: [SyncedShotReviewsDeviceDocument] = [localSnapshot.shotReviewsDoc]
        var allPrefsDocs: [SyncedPrefsDeviceDocument] = [localSnapshot.prefsDoc]
        var allBeansDocs: [SyncedBeansDeviceDocument] = [localSnapshot.beansDoc]
        var allAiReportDocs: [SyncedAiReportsDeviceDocument] = [localSnapshot.aiReportsDoc]
        var allAiPayloads: [Data] = ownAiPayload.map { [$0] } ?? []

        for (peerId, peerURL) in validDeviceDirs where peerId != deviceId {
            if let doc: SyncedCurvesDeviceDocument = try await readDeviceJSON(
                at: peerURL.appendingPathComponent(CloudDriveSyncSpec.curvesFileName),
                pendingCounter: &pendingCloudDownloads
            ) {
                try Self.validateSchemaVersion(doc.schemaVersion)
                allCurvesDocs.append(doc)
            }
            if let doc: SyncedSequencesDeviceDocument = try await readDeviceJSON(
                at: peerURL.appendingPathComponent(CloudDriveSyncSpec.sequencesFileName),
                pendingCounter: &pendingCloudDownloads
            ) {
                try Self.validateSchemaVersion(doc.schemaVersion)
                allSequencesDocs.append(doc)
            }
            if !excludeCoffeeHubDomains {
                if let doc: SyncedJournalDeviceDocument = try await readDeviceJSON(
                    at: peerURL.appendingPathComponent(CloudDriveSyncSpec.journalFileName),
                    pendingCounter: &pendingCloudDownloads
                ) {
                    try Self.validateSchemaVersion(doc.schemaVersion)
                    allJournalDocs.append(doc)
                }
                if let doc: SyncedShotReviewsDeviceDocument = try await readDeviceJSON(
                    at: peerURL.appendingPathComponent(CloudDriveSyncSpec.shotReviewsFileName),
                    pendingCounter: &pendingCloudDownloads
                ) {
                    try Self.validateSchemaVersion(doc.schemaVersion)
                    allShotReviewDocs.append(doc)
                }
            }
            if let doc: SyncedPrefsDeviceDocument = try await readDeviceJSON(
                at: peerURL.appendingPathComponent(CloudDriveSyncSpec.prefsFileName),
                pendingCounter: &pendingCloudDownloads
            ) {
                try Self.validateSchemaVersion(doc.schemaVersion)
                allPrefsDocs.append(doc)
            }
            if !excludeCoffeeHubDomains {
                if let doc: SyncedBeansDeviceDocument = try await readDeviceJSON(
                    at: peerURL.appendingPathComponent(CloudDriveSyncSpec.beansFileName),
                    pendingCounter: &pendingCloudDownloads
                ) {
                    try Self.validateSchemaVersion(doc.schemaVersion)
                    allBeansDocs.append(doc)
                }
            }
            if let doc: SyncedAiReportsDeviceDocument = try await readDeviceJSON(
                at: peerURL.appendingPathComponent(CloudDriveSyncSpec.aiReportsFileName),
                pendingCounter: &pendingCloudDownloads
            ) {
                try Self.validateSchemaVersion(doc.schemaVersion)
                allAiReportDocs.append(doc)
            }
            if aiBridge != nil {
                let aiOutcome = try await CloudDriveCoordinatedFS.readCoordinated(
                    at: peerURL.appendingPathComponent(CloudDriveSyncSpec.aiSessionsFileName),
                    maxBytes: CloudDriveSyncSpec.maxJsonFileBytes,
                    driver: ubiquitousDriver,
                    timeoutSeconds: downloadTimeoutSeconds
                )
                switch aiOutcome {
                case .data(let data):
                    allAiPayloads.append(data)
                case .missing:
                    break
                case .pendingDownload:
                    pendingCloudDownloads += 1
                }
            }
        }

        // Collect all shot shards from `shots/` + local settled shots.
        var allShotShards: [SyncedShotShardDocument] = localSnapshot.settledShots.values.map(\.shard)
        let shotDirEntries = try CloudDriveCoordinatedFS.listLogicalEntries(in: shotsDir)
        var shardReadCount = 0
        for entry in shotDirEntries where entry.logicalName.hasSuffix(".json") {
            let shotId = String(entry.logicalName.dropLast(".json".count))
            guard ShotHistoryStore.isValidShotId(shotId) else { continue }
            shardReadCount += 1
            if shardReadCount > CloudDriveSyncSpec.maxShotShards { break }
            if let localBundle = localSnapshot.settledShots[shotId],
               localBundle.rawSampleTSV != nil {
                // Local device already holds this immutable shot and its sample TSV.
                continue
            }
            if let shard: SyncedShotShardDocument = try await readDeviceJSON(
                at: entry.logicalURL,
                pendingCounter: &pendingCloudDownloads
            ) {
                try Self.validateSchemaVersion(shard.schemaVersion)
                if shard.shot.id == shotId {
                    allShotShards.append(shard)
                }
            }
        }

        // 4. Deterministic pure merges.
        var cachedCoffeeHubTombstones: [SyncTombstone] = []
        if excludeCoffeeHubDomains,
           let cacheStore = try? CoffeeHubLabRoastCacheStore(sandbox: sandbox) {
            cachedCoffeeHubTombstones = await cacheStore.deletedBrewTombstones(deviceId: deviceId)
        }
        let allShotTombstones = (excludeCoffeeHubDomains ? Array(localState.shotTombstones.values) : allJournalDocs.flatMap(\.shotTombstones))
            + externalShotTombstones
            + cachedCoffeeHubTombstones
        let mergedShots = CloudDriveSyncMerge.mergeShots(shards: allShotShards, shotTombstones: allShotTombstones)
        let mergedCurves = CloudDriveSyncMerge.mergeCurves(allCurvesDocs)
        let mergedSequences = CloudDriveSyncMerge.mergeSequences(allSequencesDocs)
        let mergedJournal = excludeCoffeeHubDomains
            ? MergedLWWResult<SyncedJournalRecord>(records: [:], tombstones: [:])
            : CloudDriveSyncMerge.mergeJournal(allJournalDocs)
        let mergedReviews = excludeCoffeeHubDomains
            ? MergedLWWResult<SyncedShotReviewRecord>(records: [:], tombstones: [:])
            : CloudDriveSyncMerge.mergeShotReviews(allShotReviewDocs, shotTombstones: allShotTombstones)
        let mergedAiReports = CloudDriveSyncMerge.mergeAiReports(allAiReportDocs)
        let mergedBeanLedger = excludeCoffeeHubDomains
            ? MergedBeanInventoryResult(deduplicatedRawEvents: [], replayableEvents: [], finalBalancesMg: [:], clampedEventIds: [])
            : CloudDriveSyncMerge.mergeBeanInventory(allBeansDocs.map(\.events))
        let mergedBeanMeta = excludeCoffeeHubDomains ? [:] : CloudDriveSyncMerge.mergeBeanMetadata(allBeansDocs)
        let mergedBatchMeta = excludeCoffeeHubDomains ? [:] : CloudDriveSyncMerge.mergeBatchMetadata(allBeansDocs)
        let mergedPrefs = CloudDriveSyncMerge.mergePreferences(
            allPrefsDocs,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper
        )

        // 5. Re-verify safety before mutating local stores.
        guard !isExtractionActive() else {
            throw CloudDriveSyncError.extractionActive
        }

        var localChangesApplied = false

        // 5a. Apply merged shots & download missing sample TSVs.
        let shotApply = try await applyMergedShots(
            mergedShots,
            localShots: localSnapshot.settledShots,
            shotsDir: shotsDir,
            pendingCounter: &pendingCloudDownloads
        )
        if shotApply.changed {
            localChangesApplied = true
        }

        // 5b. Apply curves, sequences, preferences & wallpaper (plus journal/reviews/beans ONLY in `.folderBookmark` mode).
        if try await applyMergedCurves(mergedCurves, localCurves: localSnapshot.localCurvesById) {
            localChangesApplied = true
        }
        if try await applyMergedSequences(mergedSequences, localSequences: localSnapshot.localSequencesById) {
            localChangesApplied = true
        }
        if !excludeCoffeeHubDomains {
            if try await applyMergedJournal(mergedJournal, localJournal: localSnapshot.localJournalById) {
                localChangesApplied = true
            }
            if try await applyMergedShotReviews(
                mergedReviews,
                retainedShotIds: Set(mergedShots.shards.keys).union(mergedJournal.records.keys),
                localReviews: localSnapshot.localReviewsById
            ) {
                localChangesApplied = true
            }
        }
        if try await applyMergedAiReports(
            mergedAiReports,
            localReports: localSnapshot.localAiReportsById,
            localTombstones: localSnapshot.localAiReportTombstones
        ) {
            localChangesApplied = true
        }
        if !excludeCoffeeHubDomains {
            if try await applyMergedBeans(
                mergedLedger: mergedBeanLedger,
                mergedBeanMeta: mergedBeanMeta,
                mergedBatchMeta: mergedBatchMeta,
                localBeanEvents: localSnapshot.localBeanEvents,
                localBeanMeta: localSnapshot.localBeanMeta,
                localBatchMeta: localSnapshot.localBatchMeta
            ) {
                localChangesApplied = true
            }
        }
        let prefApply = try await applyMergedPreferencesAndWallpaper(
            mergedPrefs,
            localPrefs: localSnapshot.localPreferencesByGroup,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
            assetsDir: assetsDir,
            pendingCounter: &pendingCloudDownloads
        )
        if prefApply.changed {
            localChangesApplied = true
        }
        if prefApply.wallpaperDownloaded {
            wallpaperSynced = true
        }

        // 5c. Apply AI portable sessions (and provider profiles ONLY in `.folderBookmark` mode).
        var aiResult = CloudDriveAiSyncImportResult()
        if let aiBridge, !allAiPayloads.isEmpty {
            aiResult = try await aiBridge.importMergedPortablePayloads(
                allAiPayloads,
                localDeviceId: deviceId,
                nowMs: syncTimestampMs,
                excludeProviderProfiles: excludeCoffeeHubDomains
            )
            if aiResult.localChangesApplied {
                localChangesApplied = true
            }
        }

        // 6. Update local sync state with winning baselines & tombstones.
        let updatedState = buildNextLocalState(
            mergedShots: mergedShots,
            mergedCurves: mergedCurves,
            mergedSequences: mergedSequences,
            mergedJournal: mergedJournal,
            mergedReviews: mergedReviews,
            mergedAiReports: mergedAiReports,
            mergedPrefs: mergedPrefs,
            mergedBeanLedger: mergedBeanLedger,
            mergedBeanMeta: mergedBeanMeta,
            mergedBatchMeta: mergedBatchMeta,
            previousState: localState,
            syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
            excludeCoffeeHubDomains: excludeCoffeeHubDomains,
            nowMs: syncTimestampMs
        )
        try saveLocalState(updatedState)

        return CloudDriveSyncSummary(
            shotsUploaded: shotsUploaded,
            shotsDownloaded: shotApply.downloaded,
            shotsDeleted: shotApply.deleted,
            curvesMerged: mergedCurves.records.count,
            sequencesMerged: mergedSequences.records.count,
            journalMerged: excludeCoffeeHubDomains ? 0 : mergedJournal.records.count,
            shotReviewsMerged: excludeCoffeeHubDomains ? 0 : mergedReviews.records.count,
            beanEventsMerged: excludeCoffeeHubDomains ? 0 : mergedBeanLedger.deduplicatedRawEvents.count,
            beanMetadataMerged: excludeCoffeeHubDomains ? 0 : (mergedBeanMeta.count + mergedBatchMeta.count),
            preferenceGroupsMerged: mergedPrefs.groups.count,
            wallpaperSynced: wallpaperSynced,
            aiSessionsMerged: aiResult.sessionsMerged,
            aiProfilesMerged: excludeCoffeeHubDomains ? 0 : aiResult.profilesMerged,
            aiReportsMerged: mergedAiReports.records.count,
            peerDeviceCount: peerDeviceCount,
            pendingCloudDownloads: pendingCloudDownloads,
            localChangesApplied: localChangesApplied,
            syncedAtMs: syncTimestampMs
        )
    }

    // MARK: - Local Snapshot Capture

    private struct LocalShotBundle: Sendable {
        let shard: SyncedShotShardDocument
        let rawSampleTSV: Data?
    }

    private struct LocalSnapshot: Sendable {
        let settledShots: [String: LocalShotBundle]
        let localCurvesById: [String: CustomCurveDocument]
        let localSequencesById: [String: CurveSequenceDocument]
        let localJournalById: [String: BrewJournalEntry]
        let localReviewsById: [String: ShotReviewResult]
        let localAiReportsById: [String: AiAnalysisReport]
        let localAiReportTombstones: [String: SyncTombstone]
        let localBeanEvents: [InventoryEvent]
        let localBeanMeta: [String: BeanMetadata]
        let localBatchMeta: [String: BatchMetadata]
        let localPreferencesByGroup: [String: [String: PreferenceValue]]
        let localWallpaperRef: SyncedWallpaperRef?
        let localWallpaperBytes: Data?

        let curvesDoc: SyncedCurvesDeviceDocument
        let sequencesDoc: SyncedSequencesDeviceDocument
        let journalDoc: SyncedJournalDeviceDocument
        let shotReviewsDoc: SyncedShotReviewsDeviceDocument
        let aiReportsDoc: SyncedAiReportsDeviceDocument
        let prefsDoc: SyncedPrefsDeviceDocument
        let beansDoc: SyncedBeansDeviceDocument
    }

    private func captureLocalSnapshot(
        localState: inout CloudDriveSyncLocalState,
        syncAppearanceAndWallpaper: Bool,
        excludeCoffeeHubDomains: Bool,
        nowMs: Int64
    ) async throws -> LocalSnapshot {
        // Shots
        let historyStore = try ShotHistoryStore(sandbox: sandbox, nowMs: self.nowMs)
        let rawHistoryEntries = await historyStore.allEntriesIncludingHiddenRinses()
        var settledShots: [String: LocalShotBundle] = [:]
        var currentSettledIds = Set<String>()

        for entry in rawHistoryEntries where entry.status != .notStarted && !entry.status.isUnsettled {
            guard ShotHistoryStore.isValidShotId(entry.id) else { continue }
            currentSettledIds.insert(entry.id)
            let sampleURL = sandbox.samplesDirectory.appendingPathComponent("samples-\(entry.id).tsv")
            let bevURL = sandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(entry.id).tsv")
            let compURL = sandbox.samplesDirectory.appendingPathComponent("compensation-samples-\(entry.id).tsv")
            let markersURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-\(entry.id).tsv")
            let rawTSV = try CloudDriveCoordinatedFS.readRegularFileNoFollow(at: sampleURL, maxBytes: CloudDriveSyncSpec.maxSampleFileBytes)
            let bevTSV = try CloudDriveCoordinatedFS.readRegularFileNoFollow(at: bevURL, maxBytes: CloudDriveSyncSpec.maxSampleFileBytes)
                .flatMap { String(data: $0, encoding: .utf8) }
            let compTSV = try CloudDriveCoordinatedFS.readRegularFileNoFollow(at: compURL, maxBytes: CloudDriveSyncSpec.maxSampleFileBytes)
                .flatMap { String(data: $0, encoding: .utf8) }
            let samplesSha = rawTSV.map { CloudDriveSyncSpec.sha256Hex($0) }
            let stageMarkersTSV = try CloudDriveCoordinatedFS.readRegularFileNoFollow(at: markersURL, maxBytes: CloudDriveSyncSpec.maxSampleFileBytes)
                .flatMap { data -> String? in
                    guard ShotHistoryStore.isValidStageMarkersSidecar(data, expectedRawSha256: samplesSha) else {
                        return nil
                    }
                    return String(data: data, encoding: .utf8)
                }
            let shard = SyncedShotShardDocument(
                shot: entry,
                hasSamples: rawTSV != nil,
                samplesSha256: samplesSha,
                beverageSidecarTSV: bevTSV,
                compensationSidecarTSV: compTSV,
                stageMarkersSidecarTSV: stageMarkersTSV,
                writtenByDeviceId: deviceId,
                writtenAtMs: entry.endedAtMs ?? entry.startedAtMs
            )
            settledShots[entry.id] = LocalShotBundle(shard: shard, rawSampleTSV: rawTSV)
        }

        // Detect locally deleted shots since last sync.
        for knownId in localState.knownShotIds where !currentSettledIds.contains(knownId) {
            if localState.shotTombstones[knownId] == nil {
                localState.shotTombstones[knownId] = SyncTombstone(
                    id: knownId,
                    deletedAtMs: nowMs,
                    deletedByDeviceId: deviceId
                )
            }
        }
        for currentId in currentSettledIds {
            localState.knownShotIds.insert(currentId)
            if let existing = localState.shotTombstones[currentId],
               let entry = settledShots[currentId]?.shard.shot,
               entry.startedAtMs > existing.deletedAtMs {
                localState.shotTombstones.removeValue(forKey: currentId)
            }
        }

        // Custom Curves (Schema 1–4 user drafts only; never publish built-in presets)
        let curveStore = try CustomCurveStore(sandbox: sandbox)
        let localCurves = (await curveStore.list()).filter { !$0.isBuiltInPreset && $0.id.hasPrefix("draft-") }
        let localCurvesById = Dictionary(uniqueKeysWithValues: localCurves.map { ($0.id, $0) })
        var curveRecords: [SyncedCurveRecord] = []
        for doc in localCurves {
            let encoded = CloudDriveSyncSpec.canonicalizeJSONString(try doc.encode())
            let hash = CloudDriveSyncSpec.canonicalJSONSha256Hex(encoded)
            let meta = trackLocalItem(
                id: doc.id,
                contentHash: hash,
                tracked: &localState.curves,
                tombstones: &localState.curveTombstones,
                nowMs: nowMs
            )
            curveRecords.append(SyncedCurveRecord(
                id: doc.id,
                documentJSON: encoded,
                updatedAtMs: meta.updatedAtMs,
                updatedByDeviceId: meta.updatedByDeviceId
            ))
        }
        emitLocalTombstones(
            activeIds: Set(localCurvesById.keys),
            tracked: &localState.curves,
            tombstones: &localState.curveTombstones,
            nowMs: nowMs
        )
        let curvesDoc = SyncedCurvesDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            records: curveRecords.sorted { $0.id < $1.id },
            tombstones: Array(localState.curveTombstones.values).sorted { $0.id < $1.id }
        )

        // Curve Sequences
        let sequenceStore = try CurveSequenceStore(sandbox: sandbox)
        let localSequences = await sequenceStore.list()
        let localSequencesById = Dictionary(uniqueKeysWithValues: localSequences.map { ($0.id, $0) })
        var sequenceRecords: [SyncedSequenceRecord] = []
        for doc in localSequences where doc.isUserEditable {
            let encoded = CloudDriveSyncSpec.canonicalizeJSONString(try doc.encode())
            let hash = CloudDriveSyncSpec.canonicalJSONSha256Hex(encoded)
            let meta = trackLocalItem(
                id: doc.id,
                contentHash: hash,
                tracked: &localState.sequences,
                tombstones: &localState.sequenceTombstones,
                nowMs: nowMs
            )
            sequenceRecords.append(SyncedSequenceRecord(
                id: doc.id,
                documentJSON: encoded,
                updatedAtMs: meta.updatedAtMs,
                updatedByDeviceId: meta.updatedByDeviceId
            ))
        }
        emitLocalTombstones(
            activeIds: Set(localSequencesById.keys),
            tracked: &localState.sequences,
            tombstones: &localState.sequenceTombstones,
            nowMs: nowMs
        )
        let sequencesDoc = SyncedSequencesDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            records: sequenceRecords.sorted { $0.id < $1.id },
            tombstones: Array(localState.sequenceTombstones.values).sorted { $0.id < $1.id }
        )

        // Brew Journal (skipped in `.nativePrivateUbiquity`; owned by `coffee-hub/v1/`).
        var localJournalById: [String: BrewJournalEntry] = [:]
        var journalDoc = SyncedJournalDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            records: [],
            tombstones: [],
            shotTombstones: []
        )
        if !excludeCoffeeHubDomains {
            let journalStore = try BrewJournalStore(sandbox: sandbox)
            let localJournalEntries = await journalStore.entries()
            localJournalById = Dictionary(uniqueKeysWithValues: localJournalEntries.map { ($0.observation.id, $0) })
            var journalRecords: [SyncedJournalRecord] = []
            for entry in localJournalEntries {
                let hash = try Self.hashCodable(SyncedJournalRecord(entry: entry, updatedAtMs: 0, updatedByDeviceId: ""))
                let meta = trackLocalItem(
                    id: entry.observation.id,
                    contentHash: hash,
                    tracked: &localState.journal,
                    tombstones: &localState.journalTombstones,
                    nowMs: max(nowMs, entry.notes.notesUpdatedAtMs ?? 0)
                )
                journalRecords.append(SyncedJournalRecord(
                    entry: entry,
                    updatedAtMs: max(meta.updatedAtMs, entry.notes.notesUpdatedAtMs ?? 0),
                    updatedByDeviceId: meta.updatedByDeviceId
                ))
            }
            emitLocalTombstones(
                activeIds: Set(localJournalById.keys),
                tracked: &localState.journal,
                tombstones: &localState.journalTombstones,
                nowMs: nowMs
            )
            journalDoc = SyncedJournalDeviceDocument(
                deviceId: deviceId,
                updatedAtMs: nowMs,
                records: journalRecords.sorted { $0.shotId < $1.shotId },
                tombstones: Array(localState.journalTombstones.values).sorted { $0.id < $1.id },
                shotTombstones: Array(localState.shotTombstones.values).sorted { $0.id < $1.id }
            )
        }

        // Automatic Shot Reviews (skipped in `.nativePrivateUbiquity`; owned by `coffee-hub/v1/`).
        var localReviewsById: [String: ShotReviewResult] = [:]
        var shotReviewsDoc = SyncedShotReviewsDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            records: [],
            tombstones: []
        )
        if !excludeCoffeeHubDomains {
            let reviewStore = ShotReviewAttemptsStore(sandbox: sandbox)
            localReviewsById = (try? await reviewStore.allEntries()) ?? [:]
            var reviewRecords: [SyncedShotReviewRecord] = []
            for (shotId, result) in localReviewsById {
                let hash = CloudDriveSyncSpec.sha256Hex(Data("\(result.status.rawValue)|\(result.text ?? "")".utf8))
                let meta = trackLocalItem(
                    id: shotId,
                    contentHash: hash,
                    tracked: &localState.shotReviews,
                    tombstones: &localState.shotReviewTombstones,
                    nowMs: nowMs
                )
                reviewRecords.append(SyncedShotReviewRecord(
                    shotId: shotId,
                    status: result.status,
                    text: result.text,
                    updatedAtMs: meta.updatedAtMs,
                    updatedByDeviceId: meta.updatedByDeviceId
                ))
            }
            emitLocalTombstones(
                activeIds: Set(localReviewsById.keys),
                tracked: &localState.shotReviews,
                tombstones: &localState.shotReviewTombstones,
                nowMs: nowMs
            )
            shotReviewsDoc = SyncedShotReviewsDeviceDocument(
                deviceId: deviceId,
                updatedAtMs: nowMs,
                records: reviewRecords.sorted { $0.shotId < $1.shotId },
                tombstones: Array(localState.shotReviewTombstones.values).sorted { $0.id < $1.id }
            )
        }

        // Standalone AI Analysis Reports (`files/ai_analysis_reports_v1.json` <-> `devices/<deviceId>/ai_reports.json`)
        let aiReportStore = AiAnalysisReportStore(sandbox: sandbox, clock: self.nowMs)
        let localAiReports = await aiReportStore.allReports()
        let localAiReportsById = Dictionary(uniqueKeysWithValues: localAiReports.map { ($0.id, $0) })
        let storeTombstones = await aiReportStore.allTombstones()
        for tomb in storeTombstones {
            let normalizedTomb = SyncTombstone(
                id: tomb.id,
                deletedAtMs: tomb.deletedAtMs,
                deletedByDeviceId: tomb.deletedByDeviceId == "local" ? deviceId : tomb.deletedByDeviceId
            )
            if let existing = localState.aiReportTombstones[tomb.id] {
                if normalizedTomb.deletedAtMs > existing.deletedAtMs {
                    localState.aiReportTombstones[tomb.id] = normalizedTomb
                }
            } else {
                localState.aiReportTombstones[tomb.id] = normalizedTomb
            }
        }
        var aiReportRecords: [SyncedAiReportRecord] = []
        for report in localAiReports {
            let hash = try Self.hashCodable(report)
            let tracked = trackLocalItem(
                id: report.id,
                contentHash: hash,
                tracked: &localState.aiReports,
                tombstones: &localState.aiReportTombstones,
                nowMs: max(nowMs, report.updatedAtMs)
            )
            let syncedReport = AiAnalysisReport(
                id: report.id,
                shotId: report.shotId,
                title: report.title,
                markdownBody: report.markdownBody,
                curveId: report.curveId,
                curveName: report.curveName,
                beanName: report.beanName,
                modelId: report.modelId,
                createdAtMs: report.createdAtMs,
                updatedAtMs: max(report.updatedAtMs, tracked.updatedAtMs),
                isPinned: report.isPinned
            )
            aiReportRecords.append(SyncedAiReportRecord(
                report: syncedReport,
                updatedByDeviceId: tracked.updatedByDeviceId
            ))
        }
        emitLocalTombstones(
            activeIds: Set(localAiReportsById.keys),
            tracked: &localState.aiReports,
            tombstones: &localState.aiReportTombstones,
            nowMs: nowMs
        )
        let localAiReportTombstones = localState.aiReportTombstones
        let aiReportsDoc = SyncedAiReportsDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            records: aiReportRecords.sorted { $0.id < $1.id },
            tombstones: Array(localState.aiReportTombstones.values).sorted { $0.id < $1.id }
        )

        // Preferences (strictly 22 allowlisted groups, filtered by `syncAppearanceAndWallpaper`)
        let prefStore = PreferencesStore(sandbox: sandbox)
        var localPrefsByGroup: [String: [String: PreferenceValue]] = [:]
        var prefRecords: [SyncedPreferenceGroupRecord] = []
        for group in CloudDriveSyncSpec.syncedPreferenceGroups {
            guard CloudDriveSyncSpec.isAllowedPreferenceGroup(
                group,
                includeAppearanceAndWallpaper: syncAppearanceAndWallpaper
            ) else {
                continue
            }
            let entries = try await prefStore.readEntries(group: group)
            localPrefsByGroup[group] = entries
            // Do NOT track or publish untouched empty preference groups on a fresh device,
            // otherwise an empty default group stamped with a later `nowMs` would clobber real peer settings.
            guard !entries.isEmpty || localState.preferences[group] != nil else {
                continue
            }
            let encoded = try PreferencesCodec.encode(entries)
            let hash = CloudDriveSyncSpec.sha256Hex(encoded)
            var emptyTombstones: [String: SyncTombstone] = [:]
            let meta = trackLocalItem(
                id: group,
                contentHash: hash,
                tracked: &localState.preferences,
                tombstones: &emptyTombstones,
                nowMs: nowMs
            )
            prefRecords.append(SyncedPreferenceGroupRecord(
                group: group,
                domainEntries: entries,
                updatedAtMs: meta.updatedAtMs,
                updatedByDeviceId: meta.updatedByDeviceId
            ))
        }

        // Active wallpaper (content-addressed `assets/bg-<sha256>.jpg`)
        var localWallpaperRef: SyncedWallpaperRef?
        var localWallpaperBytes: Data?
        if syncAppearanceAndWallpaper,
           case .string(let pointer)? = localPrefsByGroup[PreferenceGroup.pageBackground.rawValue]?[AppBackupSpec.backgroundPointerKey],
           let photoId = AppBackupSpec.extractActivePhotoId(fromPageBackgroundPointer: pointer) {
            let fileName = try AppBackupSpec.wallpaperFileName(id: photoId)
            let wallpaperURL = sandbox.backgroundsDirectory.appendingPathComponent(fileName)
            if let bytes = try CloudDriveCoordinatedFS.readRegularFileNoFollow(at: wallpaperURL, maxBytes: CloudDriveSyncSpec.maxWallpaperBytes) {
                let sha = CloudDriveSyncSpec.sha256Hex(bytes)
                let bgTs = localState.preferences[PreferenceGroup.pageBackground.rawValue]?.updatedAtMs ?? nowMs
                localWallpaperRef = SyncedWallpaperRef(
                    photoId: photoId,
                    sha256: sha,
                    updatedAtMs: bgTs,
                    updatedByDeviceId: deviceId
                )
                localWallpaperBytes = bytes
            }
        }
        let prefsDoc = SyncedPrefsDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            groups: prefRecords.sorted { $0.group < $1.group },
            wallpaperRef: localWallpaperRef
        )

        // Beans Inventory Ledger + Bean/Batch Metadata (skipped in `.nativePrivateUbiquity`; owned by `coffee-hub/v1/`).
        var localBeanEvents: [InventoryEvent] = []
        var localBeanMeta: [String: BeanMetadata] = [:]
        var localBatchMeta: [String: BatchMetadata] = [:]
        var beansDoc = SyncedBeansDeviceDocument(
            deviceId: deviceId,
            updatedAtMs: nowMs,
            events: [],
            beanMetadata: [],
            batchMetadata: [],
            tombstones: []
        )
        if !excludeCoffeeHubDomains {
            let beanInventory = try BeanInventoryStore(sandbox: sandbox)
            let localBatches = await beanInventory.batches()
            let batchesById = Dictionary(uniqueKeysWithValues: localBatches.map { ($0.batch.id, $0.batch) })
            localBeanEvents = await beanInventory.events()
            for ev in localBeanEvents {
                if localState.rawBeanEventsById[ev.eventId] == nil {
                    let batchPayload = (ev.kind == .add) ? batchesById[ev.batchId].map(SyncedBeanBatchPayload.init(from:)) : nil
                    localState.rawBeanEventsById[ev.eventId] = SyncedBeanEventRecord(
                        eventId: ev.eventId,
                        batchId: ev.batchId,
                        kind: SyncedBeanEventKind(domain: ev.kind),
                        deltaMg: ev.deltaMg,
                        reason: ev.reason,
                        occurredAtEpochMs: ev.occurredAtEpochMs,
                        batch: batchPayload,
                        recordedByDeviceId: deviceId
                    )
                }
            }

            let beanMetaStore = try BeanMetadataStore(sandbox: sandbox)
            localBeanMeta = await beanMetaStore.all()
            localBatchMeta = await beanMetaStore.allBatches()

            var beanMetaRecords: [SyncedBeanMetadataRecord] = []
            for (beanId, meta) in localBeanMeta {
                let payload = SyncedBeanMetadataPayload(from: meta)
                let hash = try Self.hashCodable(payload)
                var emptyTombstones: [String: SyncTombstone] = [:]
                let tracked = trackLocalItem(
                    id: beanId,
                    contentHash: hash,
                    tracked: &localState.beanMetadata,
                    tombstones: &emptyTombstones,
                    nowMs: max(nowMs, meta.updatedAt.values.max() ?? 0)
                )
                beanMetaRecords.append(SyncedBeanMetadataRecord(
                    beanId: beanId,
                    metadata: payload,
                    updatedAtMs: max(tracked.updatedAtMs, meta.updatedAt.values.max() ?? 0),
                    updatedByDeviceId: tracked.updatedByDeviceId
                ))
            }

            var batchMetaRecords: [SyncedBatchMetadataRecord] = []
            for (batchId, meta) in localBatchMeta {
                let payload = SyncedBatchMetadataPayload(from: meta)
                let hash = try Self.hashCodable(payload)
                var emptyTombstones: [String: SyncTombstone] = [:]
                let tracked = trackLocalItem(
                    id: batchId,
                    contentHash: hash,
                    tracked: &localState.batchMetadata,
                    tombstones: &emptyTombstones,
                    nowMs: max(nowMs, meta.updatedAt.values.max() ?? 0)
                )
                batchMetaRecords.append(SyncedBatchMetadataRecord(
                    batchId: batchId,
                    metadata: payload,
                    updatedAtMs: max(tracked.updatedAtMs, meta.updatedAt.values.max() ?? 0),
                    updatedByDeviceId: tracked.updatedByDeviceId
                ))
            }

            beansDoc = SyncedBeansDeviceDocument(
                deviceId: deviceId,
                updatedAtMs: nowMs,
                events: Array(localState.rawBeanEventsById.values).sorted { $0.eventId < $1.eventId },
                beanMetadata: beanMetaRecords.sorted { $0.beanId < $1.beanId },
                batchMetadata: batchMetaRecords.sorted { $0.batchId < $1.batchId },
                tombstones: []
            )
        }

        return LocalSnapshot(
            settledShots: settledShots,
            localCurvesById: localCurvesById,
            localSequencesById: localSequencesById,
            localJournalById: localJournalById,
            localReviewsById: localReviewsById,
            localAiReportsById: localAiReportsById,
            localAiReportTombstones: localAiReportTombstones,
            localBeanEvents: localBeanEvents,
            localBeanMeta: localBeanMeta,
            localBatchMeta: localBatchMeta,
            localPreferencesByGroup: localPrefsByGroup,
            localWallpaperRef: localWallpaperRef,
            localWallpaperBytes: localWallpaperBytes,
            curvesDoc: curvesDoc,
            sequencesDoc: sequencesDoc,
            journalDoc: journalDoc,
            shotReviewsDoc: shotReviewsDoc,
            aiReportsDoc: aiReportsDoc,
            prefsDoc: prefsDoc,
            beansDoc: beansDoc
        )
    }

    // MARK: - Local Apply Steps

    private func applyMergedShots(
        _ merged: MergedShotsResult,
        localShots: [String: LocalShotBundle],
        shotsDir: URL,
        pendingCounter: inout Int
    ) async throws -> (downloaded: Int, deleted: Int, changed: Bool) {
        var downloaded = 0
        var deleted = 0
        var changed = false

        // Download sample TSVs for remote shots not yet present locally (or missing local samples).
        for (shotId, shard) in merged.shards {
            let isNewShot = localShots[shotId] == nil
            if isNewShot {
                downloaded += 1
                changed = true
            }
            if shard.hasSamples {
                let localSampleURL = sandbox.samplesDirectory.appendingPathComponent("samples-\(shotId).tsv")
                if !CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: localSampleURL) {
                    let remoteTSVURL = shotsDir.appendingPathComponent("\(shotId).tsv")
                    let outcome = try await CloudDriveCoordinatedFS.readCoordinated(
                        at: remoteTSVURL,
                        maxBytes: CloudDriveSyncSpec.maxSampleFileBytes,
                        driver: ubiquitousDriver,
                        timeoutSeconds: downloadTimeoutSeconds
                    )
                    switch outcome {
                    case .data(let rawTSV):
                        if let expectedSha = shard.samplesSha256,
                           CloudDriveSyncSpec.sha256Hex(rawTSV) != expectedSha.lowercased() {
                            // Integrity mismatch on remote sample TSV: skip writing corrupt samples.
                            break
                        }
                        guard Self.isValidShotSampleTSVHeader(rawTSV) else { break }
                        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: localSampleURL)
                        if DurableFileStore.writeAtomicDurable(data: rawTSV, to: localSampleURL) {
                            changed = true
                            if let bev = shard.beverageSidecarTSV {
                                let bevURL = sandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(shotId).tsv")
                                try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: bevURL)
                                _ = DurableFileStore.writeAtomicDurable(data: Data(bev.utf8), to: bevURL)
                            }
                            if let comp = shard.compensationSidecarTSV {
                                let compURL = sandbox.samplesDirectory.appendingPathComponent("compensation-samples-\(shotId).tsv")
                                try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: compURL)
                                _ = DurableFileStore.writeAtomicDurable(data: Data(comp.utf8), to: compURL)
                            }
                            if let markers = shard.stageMarkersSidecarTSV {
                                let markersData = Data(markers.utf8)
                                if ShotHistoryStore.isValidStageMarkersSidecar(
                                    markersData,
                                    expectedRawSha256: CloudDriveSyncSpec.sha256Hex(rawTSV)
                                ) {
                                    let markersURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-\(shotId).tsv")
                                    try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: markersURL)
                                    _ = DurableFileStore.writeAtomicDurable(data: markersData, to: markersURL)
                                }
                            }
                        }
                    case .missing:
                        break
                    case .pendingDownload:
                        pendingCounter += 1
                    }
                } else if let markers = shard.stageMarkersSidecarTSV {
                    let markersURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-\(shotId).tsv")
                    try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: markersURL)
                    if !CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: markersURL),
                       let localRaw = try CloudDriveCoordinatedFS.readRegularFileNoFollow(
                           at: localSampleURL,
                           maxBytes: CloudDriveSyncSpec.maxSampleFileBytes
                       ) {
                        let markersData = Data(markers.utf8)
                        if ShotHistoryStore.isValidStageMarkersSidecar(
                            markersData,
                            expectedRawSha256: CloudDriveSyncSpec.sha256Hex(localRaw)
                        ) {
                            if DurableFileStore.writeAtomicDurable(data: markersData, to: markersURL) {
                                changed = true
                            }
                        }
                    }
                }
            }
        }

        // Remove tombstoned local shots and their sample + sidecar files.
        for deletedId in merged.deletedShotIds {
            guard ShotHistoryStore.isValidShotId(deletedId) else { continue }
            let wasPresentLocally = localShots[deletedId] != nil
            let sampleURL = sandbox.samplesDirectory.appendingPathComponent("samples-\(deletedId).tsv")
            let bevURL = sandbox.samplesDirectory.appendingPathComponent("beverage-samples-\(deletedId).tsv")
            let compURL = sandbox.samplesDirectory.appendingPathComponent("compensation-samples-\(deletedId).tsv")
            let markersURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-\(deletedId).tsv")
            let hadLocalFiles = wasPresentLocally
                || CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: sampleURL)
                || CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: bevURL)
                || CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: compURL)
                || CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: markersURL)
            if wasPresentLocally {
                deleted += 1
                changed = true
            } else if hadLocalFiles {
                changed = true
            }
            if hadLocalFiles {
                _ = DurableFileStore.removeDurable(at: sampleURL)
                _ = DurableFileStore.removeDurable(at: bevURL)
                _ = DurableFileStore.removeDurable(at: compURL)
                _ = DurableFileStore.removeDurable(at: markersURL)
            }
        }

        // Rewrite ShotHistoryStore TSVs only if shot list actually changed.
        let mergedEntries = merged.shards.values
            .map(\.shot)
            .sorted { lhs, rhs in
                if lhs.startedAtMs != rhs.startedAtMs { return lhs.startedAtMs < rhs.startedAtMs }
                return lhs.id < rhs.id
            }
        let boundedEntries = Array(mergedEntries.suffix(ShotHistoryStore.maxEntries))
        let localEntries = localShots.values
            .map(\.shard.shot)
            .sorted { lhs, rhs in
                if lhs.startedAtMs != rhs.startedAtMs { return lhs.startedAtMs < rhs.startedAtMs }
                return lhs.id < rhs.id
            }

        if boundedEntries != localEntries {
            let snapshot = Self.encodeShotHistoryBackupTSV(entries: boundedEntries)
            let store = try ShotHistoryStore(sandbox: sandbox, nowMs: self.nowMs)
            try await store.importBackupTSV(snapshot)
            changed = true
        }

        return (downloaded, deleted, changed)
    }

    private func applyMergedCurves(
        _ merged: MergedLWWResult<SyncedCurveRecord>,
        localCurves: [String: CustomCurveDocument]
    ) async throws -> Bool {
        var targetDocs: [String: CustomCurveDocument] = [:]
        for (id, rec) in merged.records {
            if let doc = try? CustomCurveDocument.decode(rec.documentJSON),
               doc.id == id,
               !doc.isBuiltInPreset,
               doc.id.hasPrefix("draft-"),
               (try? doc.validate()) != nil {
                targetDocs[id] = doc
            }
        }
        guard targetDocs != localCurves else { return false }

        let targetURL = sandbox.filesDirectory.appendingPathComponent(CustomCurveStore.fileName)
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
        if targetDocs.isEmpty {
            _ = DurableFileStore.removeDurable(at: targetURL)
            return true
        }

        let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-sync-curves")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stagedURL = tempDir.appendingPathComponent(CustomCurveStore.fileName)
        let stagedStore = try CustomCurveStore(fileURL: stagedURL)
        for id in targetDocs.keys.sorted() {
            try await stagedStore.save(targetDocs[id]!)
        }
        guard let bytes = try DurableFileStore.readData(at: stagedURL),
              DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
            throw CloudDriveSyncError.ioError("failed to persist merged custom curves")
        }
        return true
    }

    private func applyMergedSequences(
        _ merged: MergedLWWResult<SyncedSequenceRecord>,
        localSequences: [String: CurveSequenceDocument]
    ) async throws -> Bool {
        var targetDocs: [String: CurveSequenceDocument] = [:]
        for (id, rec) in merged.records {
            if let doc = try? CurveSequenceDocument.decode(rec.documentJSON),
               doc.id == id,
               doc.isUserEditable,
               (try? doc.validate()) != nil {
                targetDocs[id] = doc
            }
        }
        guard targetDocs != localSequences else { return false }

        let targetURL = sandbox.filesDirectory.appendingPathComponent(CurveSequenceStore.fileName)
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
        if targetDocs.isEmpty {
            _ = DurableFileStore.removeDurable(at: targetURL)
            return true
        }

        let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-sync-sequences")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stagedURL = tempDir.appendingPathComponent(CurveSequenceStore.fileName)
        let stagedStore = try CurveSequenceStore(fileURL: stagedURL)
        for id in targetDocs.keys.sorted() {
            try await stagedStore.save(targetDocs[id]!)
        }
        guard let bytes = try DurableFileStore.readData(at: stagedURL),
              DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
            throw CloudDriveSyncError.ioError("failed to persist merged curve sequences")
        }
        return true
    }

    private func applyMergedJournal(
        _ merged: MergedLWWResult<SyncedJournalRecord>,
        localJournal: [String: BrewJournalEntry]
    ) async throws -> Bool {
        var targetEntries: [String: BrewJournalEntry] = [:]
        for (shotId, rec) in merged.records {
            targetEntries[shotId] = BrewJournalEntry(
                observation: rec.observation.toDomain(),
                notes: rec.notes.toDomain()
            )
        }
        guard targetEntries != localJournal else { return false }

        let targetURL = sandbox.filesDirectory.appendingPathComponent(BrewJournalStore.fileName)
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
        if targetEntries.isEmpty {
            _ = DurableFileStore.removeDurable(at: targetURL)
            return true
        }

        let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-sync-journal")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let stagedURL = tempDir.appendingPathComponent(BrewJournalStore.fileName)
        let stagedStore = try BrewJournalStore(fileURL: stagedURL)
        let ordered = targetEntries.values.sorted { lhs, rhs in
            if lhs.observation.startedAtMs != rhs.observation.startedAtMs {
                return lhs.observation.startedAtMs < rhs.observation.startedAtMs
            }
            return lhs.observation.id < rhs.observation.id
        }
        for entry in ordered {
            do {
                try await stagedStore.observe(entry.observation)
                if entry.notes != BrewJournalNotes() {
                    try await stagedStore.edit(id: entry.observation.id, notes: entry.notes)
                }
            } catch {
                // Skip malformed individual remote entry rather than breaking all other entries.
                continue
            }
        }
        if let bytes = try DurableFileStore.readData(at: stagedURL) {
            guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                throw CloudDriveSyncError.ioError("failed to persist merged brew journal")
            }
        } else {
            _ = DurableFileStore.removeDurable(at: targetURL)
        }
        return true
    }

    private func applyMergedShotReviews(
        _ merged: MergedLWWResult<SyncedShotReviewRecord>,
        retainedShotIds: Set<String>,
        localReviews: [String: ShotReviewResult]
    ) async throws -> Bool {
        var target: [String: ShotReviewResult] = [:]
        for (shotId, rec) in merged.records {
            guard retainedShotIds.isEmpty || retainedShotIds.contains(shotId),
                  ShotHistoryStore.isValidShotId(shotId) else {
                continue
            }
            let result = ShotReviewResult(
                status: rec.status,
                text: rec.status == .ready ? rec.text : nil
            )
            target[shotId] = result
        }
        if target.count > ShotReviewAttemptsStore.maxEntries {
            let trimmedKeys = target.keys.sorted().suffix(ShotReviewAttemptsStore.maxEntries)
            target = Dictionary(uniqueKeysWithValues: trimmedKeys.compactMap { k in target[k].map { (k, $0) } })
        }
        guard target != localReviews else { return false }

        let targetURL = sandbox.filesDirectory.appendingPathComponent(ShotReviewAttemptsStore.fileName)
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
        if target.isEmpty {
            _ = DurableFileStore.removeDurable(at: targetURL)
            return true
        }

        var root: [String: Any] = [:]
        for (id, result) in target {
            var row: [String: Any] = ["status": result.status.rawValue]
            if let text = result.text {
                row["text"] = text
            }
            root[id] = row
        }
        let encoded = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys, .withoutEscapingSlashes])
        try PassthroughDocumentValidator.validateShotReviewAttempts(encoded)
        guard DurableFileStore.writeAtomicDurable(data: encoded, to: targetURL) else {
            throw CloudDriveSyncError.ioError("failed to persist merged shot reviews")
        }
        return true
    }

    private func applyMergedAiReports(
        _ merged: MergedLWWResult<SyncedAiReportRecord>,
        localReports: [String: AiAnalysisReport],
        localTombstones: [String: SyncTombstone]
    ) async throws -> Bool {
        var targetReportsById: [String: AiAnalysisReport] = [:]
        for (id, rec) in merged.records {
            if let clean = try? AiAnalysisReportStore.sanitize(rec.report) {
                targetReportsById[id] = clean
            }
        }
        let targetTombstones = merged.tombstones
        guard targetReportsById != localReports || targetTombstones != localTombstones else {
            return false
        }

        let targetURL = sandbox.filesDirectory.appendingPathComponent(AiAnalysisReportStore.fileName)
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)

        let store = AiAnalysisReportStore(sandbox: sandbox, clock: self.nowMs)
        do {
            try await store.replaceFromSync(
                reports: Array(targetReportsById.values),
                tombstones: Array(targetTombstones.values)
            )
        } catch {
            throw CloudDriveSyncError.ioError("failed to persist merged AI analysis reports: \(error)")
        }
        return true
    }

    private func applyMergedBeans(
        mergedLedger: MergedBeanInventoryResult,
        mergedBeanMeta: [String: BeanMetadata],
        mergedBatchMeta: [String: BatchMetadata],
        localBeanEvents: [InventoryEvent],
        localBeanMeta: [String: BeanMetadata],
        localBatchMeta: [String: BatchMetadata]
    ) async throws -> Bool {
        var changed = false

        // 1. Bean Inventory Binary Ledger
        let localEventSignature = localBeanEvents.map { "\($0.eventId):\($0.deltaMg):\($0.balanceMg)" }
        let targetEventIds = mergedLedger.replayableEvents.map(\.eventId)
        let needsLedgerRewrite = localBeanEvents.map(\.eventId) != targetEventIds
            || localBeanEvents.map(\.deltaMg) != mergedLedger.replayableEvents.map(\.deltaMg)

        if needsLedgerRewrite {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(BeanInventoryStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if mergedLedger.replayableEvents.isEmpty {
                if !localEventSignature.isEmpty {
                    _ = DurableFileStore.removeDurable(at: targetURL)
                    changed = true
                }
            } else {
                let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-sync-beans")
                defer { try? FileManager.default.removeItem(at: tempDir) }
                let stagedURL = tempDir.appendingPathComponent(BeanInventoryStore.fileName)
                let stagedStore = try BeanInventoryStore(fileURL: stagedURL)
                for ev in mergedLedger.replayableEvents {
                    switch ev.kind {
                    case .add:
                        if let batch = ev.batch?.toDomain() {
                            _ = try await stagedStore.addBatch(
                                eventId: ev.eventId,
                                batch: batch,
                                occurredAtEpochMs: ev.occurredAtEpochMs
                            )
                        }
                    case .consume:
                        let amountMg = -ev.deltaMg
                        if amountMg > 0 {
                            _ = try await stagedStore.consume(
                                eventId: ev.eventId,
                                batchId: ev.batchId,
                                amountMg: amountMg,
                                occurredAtEpochMs: ev.occurredAtEpochMs
                            )
                        }
                    case .adjust:
                        if ev.deltaMg != 0, let reason = ev.reason, !reason.isEmpty {
                            _ = try await stagedStore.adjust(
                                eventId: ev.eventId,
                                batchId: ev.batchId,
                                deltaMg: ev.deltaMg,
                                reason: reason,
                                occurredAtEpochMs: ev.occurredAtEpochMs
                            )
                        }
                    }
                }
                if let bytes = try DurableFileStore.readData(at: stagedURL) {
                    guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                        throw CloudDriveSyncError.ioError("failed to persist merged bean inventory")
                    }
                    changed = true
                }
            }
        }

        // 2. Bean & Batch Metadata
        if mergedBeanMeta != localBeanMeta || mergedBatchMeta != localBatchMeta {
            let targetURL = sandbox.filesDirectory.appendingPathComponent(BeanMetadataStore.fileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: targetURL)
            if mergedBeanMeta.isEmpty && mergedBatchMeta.isEmpty {
                _ = DurableFileStore.removeDurable(at: targetURL)
                changed = true
            } else {
                let tempDir = try makePrivateTempDirectory(prefix: "openhoyi-sync-beanmeta")
                defer { try? FileManager.default.removeItem(at: tempDir) }
                let stagedURL = tempDir.appendingPathComponent(BeanMetadataStore.fileName)
                let stagedStore = try BeanMetadataStore(fileURL: stagedURL)
                for beanId in mergedBeanMeta.keys.sorted() {
                    try await stagedStore.putBeanMetadata(beanId: beanId, metadata: mergedBeanMeta[beanId]!)
                }
                for batchId in mergedBatchMeta.keys.sorted() {
                    try await stagedStore.putBatchMetadata(batchId: batchId, metadata: mergedBatchMeta[batchId]!)
                }
                if let bytes = try DurableFileStore.readData(at: stagedURL) {
                    guard DurableFileStore.writeAtomicDurable(data: bytes, to: targetURL) else {
                        throw CloudDriveSyncError.ioError("failed to persist merged bean metadata")
                    }
                    changed = true
                }
            }
        }

        return changed
    }

    private func applyMergedPreferencesAndWallpaper(
        _ merged: MergedPreferencesResult,
        localPrefs: [String: [String: PreferenceValue]],
        syncAppearanceAndWallpaper: Bool,
        assetsDir: URL,
        pendingCounter: inout Int
    ) async throws -> (changed: Bool, wallpaperDownloaded: Bool) {
        var changed = false
        var wallpaperDownloaded = false
        let prefStore = PreferencesStore(sandbox: sandbox)

        for (group, record) in merged.groups {
            guard CloudDriveSyncSpec.isAllowedPreferenceGroup(
                group,
                includeAppearanceAndWallpaper: syncAppearanceAndWallpaper
            ) else {
                continue
            }
            let targetEntries = record.toDomainEntries()
            let existingEntries = localPrefs[group] ?? [:]
            if targetEntries != existingEntries {
                try await prefStore.writeEntries(targetEntries, group: group)
                changed = true
            }
        }

        if syncAppearanceAndWallpaper,
           let wallpaperRef = merged.winningWallpaperRef,
           AppBackupSpec.isValidWallpaperId(wallpaperRef.photoId),
           CloudDriveSyncSpec.isValidSha256Hex(wallpaperRef.sha256) {
            let localFileName = try AppBackupSpec.wallpaperFileName(id: wallpaperRef.photoId)
            let localURL = sandbox.backgroundsDirectory.appendingPathComponent(localFileName)
            try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: localURL)

            let existingMatches: Bool = {
                guard let existing = try? CloudDriveCoordinatedFS.readRegularFileNoFollow(
                    at: localURL,
                    maxBytes: CloudDriveSyncSpec.maxWallpaperBytes
                ) else {
                    return false
                }
                return CloudDriveSyncSpec.sha256Hex(existing) == wallpaperRef.sha256.lowercased()
            }()

            if !existingMatches {
                let assetName = try CloudDriveSyncSpec.wallpaperAssetFileName(sha256: wallpaperRef.sha256)
                let assetURL = assetsDir.appendingPathComponent(assetName)
                let outcome = try await CloudDriveCoordinatedFS.readCoordinated(
                    at: assetURL,
                    maxBytes: CloudDriveSyncSpec.maxWallpaperBytes,
                    driver: ubiquitousDriver,
                    timeoutSeconds: downloadTimeoutSeconds
                )
                switch outcome {
                case .data(let bytes):
                    if CloudDriveSyncSpec.sha256Hex(bytes) == wallpaperRef.sha256.lowercased(),
                       DurableFileStore.writeAtomicDurable(data: bytes, to: localURL) {
                        changed = true
                        wallpaperDownloaded = true
                    }
                case .missing:
                    break
                case .pendingDownload:
                    pendingCounter += 1
                }
            }
        }

        return (changed, wallpaperDownloaded)
    }

    // MARK: - Local Sync State Tracking

    private func trackLocalItem(
        id: String,
        contentHash: String,
        tracked: inout [String: CloudDriveSyncLocalState.TrackedItem],
        tombstones: inout [String: SyncTombstone],
        nowMs: Int64
    ) -> CloudDriveSyncLocalState.TrackedItem {
        if let existing = tracked[id], existing.contentHash == contentHash {
            return existing
        }
        let updated = CloudDriveSyncLocalState.TrackedItem(
            contentHash: contentHash,
            updatedAtMs: nowMs,
            updatedByDeviceId: deviceId
        )
        tracked[id] = updated
        if let tomb = tombstones[id], nowMs > tomb.deletedAtMs {
            tombstones.removeValue(forKey: id)
        }
        return updated
    }

    private func emitLocalTombstones(
        activeIds: Set<String>,
        tracked: inout [String: CloudDriveSyncLocalState.TrackedItem],
        tombstones: inout [String: SyncTombstone],
        nowMs: Int64
    ) {
        let removedIds = tracked.keys.filter { !activeIds.contains($0) }
        for id in removedIds {
            tracked.removeValue(forKey: id)
            tombstones[id] = SyncTombstone(
                id: id,
                deletedAtMs: nowMs,
                deletedByDeviceId: deviceId
            )
        }
    }

    private func buildNextLocalState(
        mergedShots: MergedShotsResult,
        mergedCurves: MergedLWWResult<SyncedCurveRecord>,
        mergedSequences: MergedLWWResult<SyncedSequenceRecord>,
        mergedJournal: MergedLWWResult<SyncedJournalRecord>,
        mergedReviews: MergedLWWResult<SyncedShotReviewRecord>,
        mergedAiReports: MergedLWWResult<SyncedAiReportRecord>,
        mergedPrefs: MergedPreferencesResult,
        mergedBeanLedger: MergedBeanInventoryResult,
        mergedBeanMeta: [String: BeanMetadata],
        mergedBatchMeta: [String: BatchMetadata],
        previousState: CloudDriveSyncLocalState,
        syncAppearanceAndWallpaper: Bool,
        excludeCoffeeHubDomains: Bool,
        nowMs: Int64
    ) -> CloudDriveSyncLocalState {
        var next = CloudDriveSyncLocalState()
        next.knownShotIds = Set(mergedShots.shards.keys)
        next.shotTombstones = mergedShots.tombstones

        for (id, rec) in mergedCurves.records {
            next.curves[id] = CloudDriveSyncLocalState.TrackedItem(
                contentHash: CloudDriveSyncSpec.canonicalJSONSha256Hex(rec.documentJSON),
                updatedAtMs: rec.updatedAtMs,
                updatedByDeviceId: rec.updatedByDeviceId
            )
        }
        next.curveTombstones = mergedCurves.tombstones

        for (id, rec) in mergedSequences.records {
            next.sequences[id] = CloudDriveSyncLocalState.TrackedItem(
                contentHash: CloudDriveSyncSpec.canonicalJSONSha256Hex(rec.documentJSON),
                updatedAtMs: rec.updatedAtMs,
                updatedByDeviceId: rec.updatedByDeviceId
            )
        }
        next.sequenceTombstones = mergedSequences.tombstones

        if excludeCoffeeHubDomains {
            next.journal = previousState.journal
            next.journalTombstones = previousState.journalTombstones
            next.shotReviews = previousState.shotReviews
            next.shotReviewTombstones = previousState.shotReviewTombstones
        } else {
            for (id, rec) in mergedJournal.records {
                let entry = BrewJournalEntry(observation: rec.observation.toDomain(), notes: rec.notes.toDomain())
                let hash = (try? Self.hashCodable(SyncedJournalRecord(entry: entry, updatedAtMs: 0, updatedByDeviceId: ""))) ?? ""
                next.journal[id] = CloudDriveSyncLocalState.TrackedItem(
                    contentHash: hash,
                    updatedAtMs: rec.updatedAtMs,
                    updatedByDeviceId: rec.updatedByDeviceId
                )
            }
            next.journalTombstones = mergedJournal.tombstones

            for (id, rec) in mergedReviews.records {
                let hash = CloudDriveSyncSpec.sha256Hex(Data("\(rec.status.rawValue)|\(rec.text ?? "")".utf8))
                next.shotReviews[id] = CloudDriveSyncLocalState.TrackedItem(
                    contentHash: hash,
                    updatedAtMs: rec.updatedAtMs,
                    updatedByDeviceId: rec.updatedByDeviceId
                )
            }
            next.shotReviewTombstones = mergedReviews.tombstones
        }

        for (id, rec) in mergedAiReports.records {
            let hash = (try? Self.hashCodable(rec.report)) ?? rec.id
            next.aiReports[id] = CloudDriveSyncLocalState.TrackedItem(
                contentHash: hash,
                updatedAtMs: rec.updatedAtMs,
                updatedByDeviceId: rec.updatedByDeviceId
            )
        }
        next.aiReportTombstones = mergedAiReports.tombstones

        // Preserve untracked appearance/wallpaper state if appearance sync is currently off.
        if !syncAppearanceAndWallpaper {
            for group in CloudDriveSyncSpec.appearanceAndWallpaperPreferenceGroups {
                if let prev = previousState.preferences[group] {
                    next.preferences[group] = prev
                }
            }
        }
        for (group, rec) in mergedPrefs.groups {
            let domain = rec.toDomainEntries()
            let encoded = (try? PreferencesCodec.encode(domain)) ?? Data()
            next.preferences[group] = CloudDriveSyncLocalState.TrackedItem(
                contentHash: CloudDriveSyncSpec.sha256Hex(encoded),
                updatedAtMs: rec.updatedAtMs,
                updatedByDeviceId: rec.updatedByDeviceId
            )
        }

        if excludeCoffeeHubDomains {
            next.rawBeanEventsById = previousState.rawBeanEventsById
            next.beanMetadata = previousState.beanMetadata
            next.batchMetadata = previousState.batchMetadata
        } else {
            for ev in mergedBeanLedger.deduplicatedRawEvents {
                next.rawBeanEventsById[ev.eventId] = ev
            }
            for (beanId, meta) in mergedBeanMeta {
                let hash = (try? Self.hashCodable(SyncedBeanMetadataPayload(from: meta))) ?? ""
                next.beanMetadata[beanId] = CloudDriveSyncLocalState.TrackedItem(
                    contentHash: hash,
                    updatedAtMs: max(previousState.beanMetadata[beanId]?.updatedAtMs ?? nowMs, meta.updatedAt.values.max() ?? 0),
                    updatedByDeviceId: previousState.beanMetadata[beanId]?.updatedByDeviceId ?? deviceId
                )
            }
            for (batchId, meta) in mergedBatchMeta {
                let hash = (try? Self.hashCodable(SyncedBatchMetadataPayload(from: meta))) ?? ""
                next.batchMetadata[batchId] = CloudDriveSyncLocalState.TrackedItem(
                    contentHash: hash,
                    updatedAtMs: max(previousState.batchMetadata[batchId]?.updatedAtMs ?? nowMs, meta.updatedAt.values.max() ?? 0),
                    updatedByDeviceId: previousState.batchMetadata[batchId]?.updatedByDeviceId ?? deviceId
                )
            }
        }

        return next
    }

    // MARK: - Helpers & Validation

    private func readDeviceJSON<T: Decodable>(
        at url: URL,
        pendingCounter: inout Int
    ) async throws -> T? {
        let outcome = try await CloudDriveCoordinatedFS.readCoordinated(
            at: url,
            maxBytes: CloudDriveSyncSpec.maxJsonFileBytes,
            driver: ubiquitousDriver,
            timeoutSeconds: downloadTimeoutSeconds
        )
        switch outcome {
        case .data(let data):
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw CloudDriveSyncError.corruptedPayload("failed to decode \(url.lastPathComponent)")
            }
        case .missing:
            return nil
        case .pendingDownload:
            pendingCounter += 1
            return nil
        }
    }

    private func validateSyncRootDirectory(at rootURL: URL) throws {
        var coordinatorError: NSError?
        var validationError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: rootURL, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                try CloudDriveFolderAccess.validateDirectoryAndNotSymlink(
                    originalURL: rootURL,
                    coordinatedURL: coordinatedURL
                )
            } catch {
                validationError = error
            }
        }
        if let coordinatorError {
            throw CloudDriveCoordinatedFS.mapIOError(coordinatorError)
        }
        if let validationError {
            throw CloudDriveCoordinatedFS.mapIOError(validationError)
        }
    }

    private func ensurePrivateLocalSyncStateDirectory() throws {
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: localStateDirectoryURL)
        var st = stat()
        if lstat(localStateDirectoryURL.path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw CloudDriveSyncError.notADirectory(CloudDriveSyncSpec.localSyncStateDirectoryName)
            }
            return
        }
        try FileManager.default.createDirectory(
            at: localStateDirectoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(localStateDirectoryURL.path, S_IRWXU)
    }

    private func loadLocalState() throws -> CloudDriveSyncLocalState {
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: localStateFileURL)
        guard let data = try DurableFileStore.readData(at: localStateFileURL) else {
            return CloudDriveSyncLocalState()
        }
        return (try? JSONDecoder().decode(CloudDriveSyncLocalState.self, from: data))
            ?? CloudDriveSyncLocalState()
    }

    private func saveLocalState(_ state: CloudDriveSyncLocalState) throws {
        try ensurePrivateLocalSyncStateDirectory()
        try CloudDriveCoordinatedFS.rejectSymlinkIfPresent(at: localStateFileURL)
        let data = try Self.encodePrettyJSON(state)
        guard DurableFileStore.writeAtomicDurable(data: data, to: localStateFileURL) else {
            throw CloudDriveSyncError.ioError("failed to persist local sync baseline")
        }
    }

    private func makePrivateTempDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return dir
    }

    private static func validateSchemaVersion(_ version: Int) throws {
        guard version > 0 else {
            throw CloudDriveSyncError.corruptedPayload("invalid schemaVersion \(version)")
        }
        guard version <= CloudDriveSyncSpec.schemaVersion else {
            throw CloudDriveSyncError.unsupportedSchemaVersion(version)
        }
    }

    private static func encodePrettyJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func hashCodable<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        return CloudDriveSyncSpec.sha256Hex(data)
    }

    private static func isValidShotSampleTSVHeader(_ data: Data) -> Bool {
        guard let text = String(data: data, encoding: .utf8),
              let firstLine = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return false
        }
        let header = firstLine.hasSuffix("\r") ? String(firstLine.dropLast()) : String(firstLine)
        return header == "# openhoyi-shot-points-v1"
            || header == "# openhoyi-shot-points-v2"
            || header == "# openhoyi-shot-points-v3"
            || header == "# openhoyi-shot-points-v4"
            || header == "# openhoyi-shot-points-v5"
    }

    // MARK: - ShotHistoryStore TSV Bridge Encoder (1:1 Wire Compatible)

    private static func encodeShotHistoryBackupTSV(
        entries: [ShotHistoryEntry]
    ) -> ShotHistoryStore.BackupTSVSnapshot {
        let body = entries.map(encodeShotHistoryRow).joined(separator: "\n")
        let entriesTSV = entries.isEmpty ? "" : (body + "\n")

        let timingEntries = entries.compactMap { entry -> (id: String, curveId: String, startedAtMs: Int64, interrupted: Bool, seconds: Int?)? in
            guard let interrupted = entry.machineTimingInterrupted else { return nil }
            return (
                id: entry.id,
                curveId: entry.curveId,
                startedAtMs: entry.startedAtMs,
                interrupted: interrupted,
                seconds: interrupted ? entry.observedMachineElapsedSeconds : nil
            )
        }.sorted { lhs, rhs in
            if lhs.startedAtMs != rhs.startedAtMs { return lhs.startedAtMs < rhs.startedAtMs }
            if lhs.id != rhs.id { return lhs.id < rhs.id }
            return lhs.curveId < rhs.curveId
        }

        let timingTSV: String?
        if timingEntries.isEmpty {
            timingTSV = nil
        } else {
            let timingBody = timingEntries.map { row in
                [
                    base64UrlEncode(row.id),
                    base64UrlEncode(row.curveId),
                    String(row.startedAtMs),
                    row.interrupted ? "true" : "false",
                    row.seconds.map(String.init) ?? "",
                ].joined(separator: "\t")
            }.joined(separator: "\n")
            timingTSV = "1\t\(base64UrlSha256(timingBody))\n\(timingBody)"
        }

        return ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: entriesTSV,
            timingEvidenceTSV: timingTSV
        )
    }

    private static func encodeShotHistoryRow(_ value: ShotHistoryEntry) -> String {
        let endedText = value.endedAtMs.map(String.init) ?? ""
        let elapsedText = value.elapsedMs.map(String.init) ?? ""
        let weightText = value.weightHundredthsGram.map(String.init) ?? ""
        let slotText = value.slot.map(String.init) ?? ""
        let machineElapsed = value.machineTimingInterrupted == true ? nil : value.observedMachineElapsedSeconds
        let machineElapsedText = machineElapsed.map(String.init) ?? ""
        let coverageText = value.observedSampleCoverageMs.map(String.init) ?? ""
        return [
            base64UrlEncode(value.id),
            base64UrlEncode(value.curveId),
            String(value.startedAtMs),
            endedText,
            elapsedText,
            value.status.rawValue,
            base64UrlEncode(value.reason ?? ""),
            weightText,
            slotText,
            value.observedRunning ? "true" : "false",
            machineElapsedText,
            String(value.timingEvidenceVersion),
            coverageText,
        ].joined(separator: "\t")
    }

    private static func base64UrlEncode(_ text: String) -> String {
        Data(text.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64UrlSha256(_ body: String) -> String {
        let digest = Data(SHA256.hash(data: Data(body.utf8)))
        return digest.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
