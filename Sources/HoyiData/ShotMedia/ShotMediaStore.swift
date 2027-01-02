import CryptoKit
import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Sandbox-isolated, backup-excluded store for extraction video clips (`<sandbox>/shot_media/`).
///
/// Security & durability invariants:
/// - All `shotId` inputs are strictly validated via `ShotHistoryStore.isValidShotId(_:)`.
/// - All directory and file reads/writes reject symlinks (`lstat` + `O_NOFOLLOW`) and escape paths.
/// - Video clips and `<shotId>.media.json` sidecars are written atomically with `F_FULLFSYNC`.
/// - Rolling cache evicts oldest unpinned clips when ready clip count or byte quota is exceeded,
///   while never immediately evicting the clip currently being saved.
/// - Pinned clips are guarded by `quota.maxTotalBytes` & `quota.maxClipCount` (`pinBudgetExceeded`)
///   and reclaimed unconditionally during `reconcile(survivingShotIds:)` once their parent shot
///   expires from `ShotHistoryStore`.
public actor ShotMediaStore {
    public static let keyframesDirectoryName = "keyframes"
    public static let mediaMetadataSuffix = ".media.json"
    public static let videoFileSuffix = ".mp4"
    private static let keyframeSheetSuffix = "-sheet.jpg"
    private static let keyframeDetailMarker = "-detail-"
    private static let keyframeFileExtension = ".jpg"

    public let sandbox: StorageSandbox
    private var quota: ShotMediaQuota
    private var records: [String: ShotMediaRecord] = [:]
    private var isLoaded = false

    public nonisolated var mediaDirectory: URL {
        sandbox.shotMediaDirectory
    }

    public nonisolated var keyframesDirectory: URL {
        sandbox.shotMediaDirectory.appendingPathComponent(Self.keyframesDirectoryName, isDirectory: true)
    }

    public init(sandbox: StorageSandbox, quota: ShotMediaQuota = .default) {
        self.sandbox = sandbox
        self.quota = quota
    }

    // MARK: - Deterministic Path Resolvers (Nonisolated, Validated)

    public nonisolated func videoFileURL(forShotId shotId: String) -> URL? {
        guard ShotHistoryStore.isValidShotId(shotId) else { return nil }
        guard !Self.isSymlink(sandbox.rootDirectory),
              !Self.isSymlink(sandbox.shotMediaDirectory) else {
            return nil
        }
        let url = sandbox.shotMediaDirectory
            .appendingPathComponent("\(shotId)\(Self.videoFileSuffix)")
            .standardizedFileURL
        guard Self.isStrictlyInside(url, directory: sandbox.shotMediaDirectory),
              !Self.isSymlink(url) else {
            return nil
        }
        return url
    }

    public nonisolated func keyframeSheetURL(forShotId shotId: String) -> URL? {
        guard ShotHistoryStore.isValidShotId(shotId) else { return nil }
        guard !Self.isSymlink(sandbox.rootDirectory),
              !Self.isSymlink(sandbox.shotMediaDirectory),
              !Self.isSymlink(keyframesDirectory) else {
            return nil
        }
        let url = keyframesDirectory
            .appendingPathComponent("\(shotId)\(Self.keyframeSheetSuffix)")
            .standardizedFileURL
        guard Self.isStrictlyInside(url, directory: keyframesDirectory),
              !Self.isSymlink(url) else {
            return nil
        }
        return url
    }

    public nonisolated func keyframeDetailURL(forShotId shotId: String, index: Int) -> URL? {
        guard ShotHistoryStore.isValidShotId(shotId), index >= 0 else { return nil }
        guard !Self.isSymlink(sandbox.rootDirectory),
              !Self.isSymlink(sandbox.shotMediaDirectory),
              !Self.isSymlink(keyframesDirectory) else {
            return nil
        }
        let url = keyframesDirectory
            .appendingPathComponent("\(shotId)\(Self.keyframeDetailMarker)\(index)\(Self.keyframeFileExtension)")
            .standardizedFileURL
        guard Self.isStrictlyInside(url, directory: keyframesDirectory),
              !Self.isSymlink(url) else {
            return nil
        }
        return url
    }

    // MARK: - Queries

    public func record(forShotId shotId: String) -> ShotMediaRecord? {
        guard ShotHistoryStore.isValidShotId(shotId) else { return nil }
        loadIfNeededBestEffortLocked()
        return records[shotId]
    }

    public func allRecords() -> [ShotMediaRecord] {
        loadIfNeededBestEffortLocked()
        return records.values.sorted { lhs, rhs in
            if lhs.createdAtMs != rhs.createdAtMs {
                return lhs.createdAtMs > rhs.createdAtMs
            }
            return lhs.shotId > rhs.shotId
        }
    }

    public func storageUsage() -> ShotMediaStorageUsage {
        loadIfNeededBestEffortLocked()
        var readyCount = 0
        var pendingCount = 0
        var pinnedCount = 0
        var totalBytes: Int64 = 0
        var pinnedBytes: Int64 = 0
        var unpinnedBytes: Int64 = 0

        for record in records.values {
            let localBytes = Self.localSizeBytes(for: record)
            if record.transferState == .ready {
                readyCount += 1
            } else if record.transferState == .pendingDownload {
                pendingCount += 1
            }
            totalBytes += localBytes
            if record.pinned {
                pinnedCount += 1
                pinnedBytes += localBytes
            } else {
                unpinnedBytes += localBytes
            }
        }

        return ShotMediaStorageUsage(
            totalClipCount: records.count,
            readyClipCount: readyCount,
            pendingClipCount: pendingCount,
            pinnedClipCount: pinnedCount,
            totalBytes: totalBytes,
            pinnedBytes: pinnedBytes,
            unpinnedBytes: unpinnedBytes,
            quota: quota
        )
    }

    // MARK: - Mutations

    /// Forces a clean reload from disk (for example after backup restore or sandbox switch).
    public func reload() throws {
        isLoaded = false
        records = [:]
        try loadIfNeededLocked()
    }

    /// Atomically persists `<shotId>.mp4` and `<shotId>.media.json`, computing actual byte size
    /// and SHA-256 digest, invalidating any stale keyframe cache, and enforcing rolling eviction.
    public func saveClip(record: ShotMediaRecord, sourceVideoURL: URL) throws -> ShotMediaRecord {
        try Self.validateShotId(record.shotId)
        try ensureMediaDirectoriesLocked()
        try loadIfNeededLocked()

        let destVideoURL = try validatedVideoURL(forShotId: record.shotId)
        let destMetaURL = try validatedMetadataURL(forShotId: record.shotId)
        try Self.ensureNotSymlink(sourceVideoURL)
        try Self.ensureNotSymlink(destVideoURL)
        try Self.ensureNotSymlink(destMetaURL)

        let sourceSize = try Self.regularFileSizeNoFollow(at: sourceVideoURL)
        if record.pinned {
            try validatePinBudgetLocked(addingBytes: sourceSize, forShotId: record.shotId)
        }

        let (actualSizeBytes, actualSha256) = try Self.copyVideoAtomicallyAndHash(
            from: sourceVideoURL,
            to: destVideoURL
        )

        var normalized = record
        normalized.sizeBytes = actualSizeBytes
        normalized.sha256 = actualSha256
        normalized.transferState = .ready
        normalized.lastError = nil

        try writeMetadataLocked(normalized, to: destMetaURL)
        try removeKeyframesLocked(forShotId: record.shotId)
        records[record.shotId] = normalized

        try evictUnpinnedExceedingQuotaLocked(protectingShotId: record.shotId)
        return normalized
    }

    /// Atomically persists metadata for an unready clip (`.pendingDownload` or `.failed`).
    public func savePendingRecord(_ record: ShotMediaRecord) throws -> ShotMediaRecord {
        try Self.validateShotId(record.shotId)
        try ensureMediaDirectoriesLocked()
        try loadIfNeededLocked()

        let destMetaURL = try validatedMetadataURL(forShotId: record.shotId)
        try Self.ensureNotSymlink(destMetaURL)

        var normalized = record
        if normalized.transferState == .ready {
            normalized.transferState = .pendingDownload
        }
        if normalized.pinned {
            try validatePinBudgetLocked(addingBytes: Self.localSizeBytes(for: normalized), forShotId: record.shotId)
        }

        try writeMetadataLocked(normalized, to: destMetaURL)
        records[record.shotId] = normalized
        return normalized
    }

    /// Toggles pin status for an existing media record, rejecting pins that would exceed quota.
    public func setPinned(_ pinned: Bool, forShotId shotId: String) throws -> ShotMediaRecord {
        try Self.validateShotId(shotId)
        try ensureMediaDirectoriesLocked()
        try loadIfNeededLocked()

        guard var target = records[shotId] else {
            throw ShotMediaStoreError.notFound(shotId)
        }
        if target.pinned == pinned {
            return target
        }

        if pinned {
            try validatePinBudgetLocked(addingBytes: Self.localSizeBytes(for: target), forShotId: shotId)
        }

        target.pinned = pinned
        let metaURL = try validatedMetadataURL(forShotId: shotId)
        try writeMetadataLocked(target, to: metaURL)
        records[shotId] = target
        return target
    }

    /// Persists timeline offset adjustment (manual, anchor, or visual auto-alignment), invalidates
    /// cached keyframes for `shotId`, and promotes `calibrationState` to `.calibrated` when `markCalibrated` is true.
    public func updateManualOffset(
        adjustMs: Int64,
        markCalibrated: Bool,
        alignmentMethod: ShotMediaAlignmentMethod? = nil,
        autoAlignConfidence: Double? = nil,
        forShotId shotId: String
    ) throws -> ShotMediaRecord {
        try Self.validateShotId(shotId)
        try ensureMediaDirectoriesLocked()
        try loadIfNeededLocked()

        guard var target = records[shotId] else {
            throw ShotMediaStoreError.notFound(shotId)
        }

        target.manualOffsetAdjustMs = adjustMs
        if markCalibrated {
            target.calibrationState = .calibrated
        }
        if let alignmentMethod {
            target.alignmentMethod = alignmentMethod
            if alignmentMethod == .visualAuto {
                target.autoAlignConfidence = autoAlignConfidence.map { min(1.0, max(0.0, $0)) }
            } else {
                target.autoAlignConfidence = nil
            }
        } else if adjustMs == 0 && target.alignmentMethod == .visualAuto {
            target.alignmentMethod = .hardware
            target.autoAlignConfidence = nil
        }

        let metaURL = try validatedMetadataURL(forShotId: shotId)
        try writeMetadataLocked(target, to: metaURL)
        records[shotId] = target
        try removeKeyframesLocked(forShotId: shotId)
        return target
    }

    /// Persists user clockwise display rotation (`0/90/180/270` degrees) and invalidates cached
    /// derived keyframes so AI visual contact sheets re-render upright on next review.
    public func updateDisplayRotation(
        degrees: Int,
        forShotId shotId: String
    ) throws -> ShotMediaRecord {
        try Self.validateShotId(shotId)
        try ensureMediaDirectoriesLocked()
        try loadIfNeededLocked()

        guard var target = records[shotId] else {
            throw ShotMediaStoreError.notFound(shotId)
        }

        let normalized = ShotMediaRecord.normalizedDisplayRotationDegrees(degrees)
        if target.displayRotationDegrees == normalized {
            return target
        }

        target.displayRotationDegrees = normalized
        let metaURL = try validatedMetadataURL(forShotId: shotId)
        try writeMetadataLocked(target, to: metaURL)
        records[shotId] = target
        try removeKeyframesLocked(forShotId: shotId)
        return target
    }

    /// Deletes video, metadata, and cached keyframes for `shotId`. Idempotent when absent.
    public func deleteMedia(forShotId shotId: String) throws {
        try Self.validateShotId(shotId)
        try loadIfNeededLocked()
        try removeAllArtifactsLocked(forShotId: shotId)
        records.removeValue(forKey: shotId)
    }

    /// Deletes all unpinned clips and returns the count of removed records.
    public func pruneUnpinnedNow() throws -> Int {
        try loadIfNeededLocked()
        let unpinnedIds = records.values
            .filter { !$0.pinned }
            .map(\.shotId)
            .sorted()
        for shotId in unpinnedIds {
            try removeAllArtifactsLocked(forShotId: shotId)
            records.removeValue(forKey: shotId)
        }
        return unpinnedIds.count
    }

    /// Updates rolling quota and immediately evicts oldest unpinned clips exceeding the new bounds.
    public func updateQuota(_ quota: ShotMediaQuota) throws {
        try loadIfNeededLocked()
        self.quota = quota
        try evictUnpinnedExceedingQuotaLocked(protectingShotId: nil)
    }

    /// Reconciles local media against `ShotHistoryStore`'s surviving shot IDs.
    /// Reclaims all orphaned media (including pinned clips whose parent shot expired after 30 days
    /// as well as untracked orphan `.mp4` / `.media.json` / keyframe files on disk) and returns
    /// the number of unique orphaned `shotId`s cleaned up.
    public func reconcile(survivingShotIds: Set<String>) throws -> Int {
        try loadIfNeededLocked()
        var reclaimedShotIds = Set<String>()

        let trackedOrphans = records.keys.filter { !survivingShotIds.contains($0) }.sorted()
        for shotId in trackedOrphans {
            try removeAllArtifactsLocked(forShotId: shotId)
            records.removeValue(forKey: shotId)
            reclaimedShotIds.insert(shotId)
        }

        // Sweep any untracked orphan files directly on disk inside shot_media/.
        let mediaChildren = try Self.listDirectoryEntriesNoFollow(at: sandbox.shotMediaDirectory)
        for name in mediaChildren {
            if name == Self.keyframesDirectoryName || name.hasPrefix(".") {
                continue
            }
            let fileURL = sandbox.shotMediaDirectory.appendingPathComponent(name)
            try Self.ensureNotSymlink(fileURL)
            if name.hasSuffix(Self.videoFileSuffix) {
                let shotId = String(name.dropLast(Self.videoFileSuffix.count))
                if ShotHistoryStore.isValidShotId(shotId), !survivingShotIds.contains(shotId) {
                    try Self.removeRegularFileIfPresent(at: fileURL)
                    reclaimedShotIds.insert(shotId)
                }
            } else if name.hasSuffix(Self.mediaMetadataSuffix) {
                let shotId = String(name.dropLast(Self.mediaMetadataSuffix.count))
                if ShotHistoryStore.isValidShotId(shotId), !survivingShotIds.contains(shotId) {
                    try Self.removeRegularFileIfPresent(at: fileURL)
                    reclaimedShotIds.insert(shotId)
                }
            }
        }

        // Sweep any untracked orphan keyframe cache files inside shot_media/keyframes/.
        let keyframeChildren = try Self.listDirectoryEntriesNoFollow(at: keyframesDirectory)
        for name in keyframeChildren {
            if name.hasPrefix(".") {
                continue
            }
            let fileURL = keyframesDirectory.appendingPathComponent(name)
            try Self.ensureNotSymlink(fileURL)
            if let shotId = Self.extractKeyframeShotId(from: name), !survivingShotIds.contains(shotId) {
                try Self.removeRegularFileIfPresent(at: fileURL)
                reclaimedShotIds.insert(shotId)
            }
        }

        return reclaimedShotIds.count
    }

    /// Removes derived keyframe cache files for `shotId` without altering the video or metadata.
    public func invalidateKeyframeCache(forShotId shotId: String) throws {
        try Self.validateShotId(shotId)
        try removeKeyframesLocked(forShotId: shotId)
    }

    // MARK: - Internal Helpers

    private static func validateShotId(_ shotId: String) throws {
        guard ShotHistoryStore.isValidShotId(shotId) else {
            throw ShotMediaStoreError.invalidShotId(shotId)
        }
    }

    private static func localSizeBytes(for record: ShotMediaRecord) -> Int64 {
        record.transferState == .ready ? max(0, record.sizeBytes) : 0
    }

    private func validatedVideoURL(forShotId shotId: String) throws -> URL {
        try Self.validateShotId(shotId)
        let url = sandbox.shotMediaDirectory
            .appendingPathComponent("\(shotId)\(Self.videoFileSuffix)")
            .standardizedFileURL
        guard Self.isStrictlyInside(url, directory: sandbox.shotMediaDirectory) else {
            throw ShotMediaStoreError.invalidShotId(shotId)
        }
        return url
    }

    private func validatedMetadataURL(forShotId shotId: String) throws -> URL {
        try Self.validateShotId(shotId)
        let url = sandbox.shotMediaDirectory
            .appendingPathComponent("\(shotId)\(Self.mediaMetadataSuffix)")
            .standardizedFileURL
        guard Self.isStrictlyInside(url, directory: sandbox.shotMediaDirectory) else {
            throw ShotMediaStoreError.invalidShotId(shotId)
        }
        return url
    }

    private func ensureMediaDirectoriesLocked() throws {
        try Self.ensureNotSymlink(sandbox.rootDirectory)
        try Self.ensureNotSymlink(sandbox.shotMediaDirectory)
        do {
            try sandbox.prepareDirectories()
        } catch StorageSandboxError.symlinkPath(let path) {
            throw ShotMediaStoreError.symlinkDetected(URL(fileURLWithPath: path).lastPathComponent)
        } catch {
            throw ShotMediaStoreError.ioFailed(error.localizedDescription)
        }

        // Ensure private keyframes subdirectory with 0o700 permissions and no symlink.
        var st = stat()
        if lstat(keyframesDirectory.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw ShotMediaStoreError.symlinkDetected(keyframesDirectory.lastPathComponent)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw ShotMediaStoreError.ioFailed("keyframes path is not a directory")
            }
            if (st.st_mode & 0o777) != 0o700 {
                guard chmod(keyframesDirectory.path, S_IRWXU) == 0 else {
                    throw ShotMediaStoreError.ioFailed("failed to tighten keyframes directory permissions")
                }
            }
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: keyframesDirectory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                _ = chmod(keyframesDirectory.path, S_IRWXU)
            } catch {
                throw ShotMediaStoreError.ioFailed(error.localizedDescription)
            }
        }
    }

    private func loadIfNeededBestEffortLocked() {
        guard !isLoaded else { return }
        try? loadIfNeededLocked()
    }

    private func loadIfNeededLocked() throws {
        guard !isLoaded else { return }

        var st = stat()
        if lstat(sandbox.shotMediaDirectory.path, &st) != 0 {
            if errno == ENOENT {
                records = [:]
                isLoaded = true
                return
            }
            throw ShotMediaStoreError.ioFailed("unable to stat shot_media directory")
        }
        try Self.ensureNotSymlink(sandbox.rootDirectory)
        try Self.ensureNotSymlink(sandbox.shotMediaDirectory)

        let children = try Self.listDirectoryEntriesNoFollow(at: sandbox.shotMediaDirectory)
        let decoder = JSONDecoder()
        var loaded: [String: ShotMediaRecord] = [:]

        for name in children {
            guard !name.hasPrefix("."), name.hasSuffix(Self.mediaMetadataSuffix) else {
                continue
            }
            let shotId = String(name.dropLast(Self.mediaMetadataSuffix.count))
            guard ShotHistoryStore.isValidShotId(shotId) else {
                continue
            }
            let metaURL = sandbox.shotMediaDirectory.appendingPathComponent(name)
            guard let data = try Self.readRegularFileDataNoFollow(at: metaURL) else {
                continue
            }
            guard var record = try? decoder.decode(ShotMediaRecord.self, from: data),
                  record.shotId == shotId else {
                continue
            }
            if record.transferState == .ready, record.sizeBytes <= 0 {
                let videoURL = sandbox.shotMediaDirectory.appendingPathComponent("\(shotId)\(Self.videoFileSuffix)")
                if let actualSize = try? Self.regularFileSizeNoFollow(at: videoURL) {
                    record.sizeBytes = actualSize
                }
            }
            loaded[shotId] = record
        }

        records = loaded
        isLoaded = true
    }

    private func validatePinBudgetLocked(addingBytes targetBytes: Int64, forShotId shotId: String) throws {
        let existingPinned = records.values.filter { $0.pinned && $0.shotId != shotId }
        let pinnedBytes = existingPinned.reduce(Int64(0)) { $0 + Self.localSizeBytes(for: $1) }
        let pinnedCount = existingPinned.count
        if pinnedBytes + max(0, targetBytes) > quota.maxTotalBytes || (pinnedCount + 1) > quota.maxClipCount {
            throw ShotMediaStoreError.pinBudgetExceeded
        }
    }

    private func evictUnpinnedExceedingQuotaLocked(protectingShotId: String?) throws {
        let readyRecords = records.values.filter { $0.transferState == .ready }
        var readyCount = readyRecords.count
        var readyBytes = readyRecords.reduce(Int64(0)) { $0 + Self.localSizeBytes(for: $1) }

        guard readyCount > quota.maxClipCount || readyBytes > quota.maxTotalBytes else {
            return
        }

        let candidates = records.values
            .filter { !$0.pinned && $0.transferState == .ready && $0.shotId != protectingShotId }
            .sorted { lhs, rhs in
                if lhs.createdAtMs != rhs.createdAtMs {
                    return lhs.createdAtMs < rhs.createdAtMs
                }
                return lhs.shotId < rhs.shotId
            }

        for candidate in candidates {
            guard readyCount > quota.maxClipCount || readyBytes > quota.maxTotalBytes else {
                break
            }
            try removeAllArtifactsLocked(forShotId: candidate.shotId)
            records.removeValue(forKey: candidate.shotId)
            readyCount -= 1
            readyBytes -= Self.localSizeBytes(for: candidate)
        }
    }

    private func writeMetadataLocked(_ record: ShotMediaRecord, to url: URL) throws {
        try Self.ensureNotSymlink(url)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded: Data
        do {
            encoded = try encoder.encode(record)
        } catch {
            throw ShotMediaStoreError.ioFailed(error.localizedDescription)
        }
        guard DurableFileStore.writeAtomicDurable(data: encoded, to: url) else {
            throw ShotMediaStoreError.ioFailed("failed to persist \(url.lastPathComponent)")
        }
    }

    private func removeAllArtifactsLocked(forShotId shotId: String) throws {
        let videoURL = try validatedVideoURL(forShotId: shotId)
        let metaURL = try validatedMetadataURL(forShotId: shotId)
        try Self.removeRegularFileIfPresent(at: videoURL)
        try Self.removeRegularFileIfPresent(at: metaURL)
        try removeKeyframesLocked(forShotId: shotId)
    }

    private func removeKeyframesLocked(forShotId shotId: String) throws {
        let entries = try Self.listDirectoryEntriesNoFollow(at: keyframesDirectory)
        let exactSheet = "\(shotId)\(Self.keyframeSheetSuffix)"
        let detailPrefix = "\(shotId)\(Self.keyframeDetailMarker)"

        for name in entries {
            let matchesSheet = (name == exactSheet)
            let matchesDetail: Bool
            if name.hasPrefix(detailPrefix), name.hasSuffix(Self.keyframeFileExtension) {
                let indexPart = name.dropFirst(detailPrefix.count).dropLast(Self.keyframeFileExtension.count)
                matchesDetail = !indexPart.isEmpty && indexPart.allSatisfy(\.isASCII) && indexPart.allSatisfy(\.isNumber)
            } else {
                matchesDetail = false
            }

            if matchesSheet || matchesDetail {
                let url = keyframesDirectory.appendingPathComponent(name)
                try Self.removeRegularFileIfPresent(at: url)
            }
        }
    }

    // MARK: - POSIX Symlink-Safe File Operations

    private static func isSymlink(_ url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func ensureNotSymlink(_ url: URL) throws {
        if isSymlink(url) {
            throw ShotMediaStoreError.symlinkDetected(url.lastPathComponent)
        }
    }

    private static func isStrictlyInside(_ url: URL, directory: URL) -> Bool {
        let dirPath = directory.standardizedFileURL.path
        let candidate = url.standardizedFileURL.path
        return candidate.hasPrefix(dirPath + "/")
    }

    private static func listDirectoryEntriesNoFollow(at dirURL: URL) throws -> [String] {
        var st = stat()
        if lstat(dirURL.path, &st) != 0 {
            if errno == ENOENT {
                return []
            }
            throw ShotMediaStoreError.ioFailed("unable to stat directory \(dirURL.lastPathComponent)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw ShotMediaStoreError.symlinkDetected(dirURL.lastPathComponent)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw ShotMediaStoreError.ioFailed("\(dirURL.lastPathComponent) is not a directory")
        }
        do {
            return try FileManager.default.contentsOfDirectory(atPath: dirURL.path).sorted()
        } catch {
            throw ShotMediaStoreError.ioFailed(error.localizedDescription)
        }
    }

    private static func regularFileSizeNoFollow(at url: URL) throws -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw ShotMediaStoreError.invalidSourceFile(url.lastPathComponent)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw ShotMediaStoreError.symlinkDetected(url.lastPathComponent)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw ShotMediaStoreError.invalidSourceFile(url.lastPathComponent)
        }
        return Int64(st.st_size)
    }

    private static func readRegularFileDataNoFollow(at url: URL) throws -> Data? {
        try ensureNotSymlink(url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT {
                return nil
            }
            if err == ELOOP {
                throw ShotMediaStoreError.symlinkDetected(url.lastPathComponent)
            }
            throw ShotMediaStoreError.ioFailed("failed to open \(url.lastPathComponent)")
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw ShotMediaStoreError.ioFailed("\(url.lastPathComponent) is not a regular file")
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw ShotMediaStoreError.ioFailed("read failed for \(url.lastPathComponent)")
            }
        }
    }

    private static func removeRegularFileIfPresent(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) != 0 {
            if errno == ENOENT {
                return
            }
            throw ShotMediaStoreError.ioFailed("unable to stat \(url.lastPathComponent)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw ShotMediaStoreError.symlinkDetected(url.lastPathComponent)
        }
        guard DurableFileStore.removeDurable(at: url) else {
            throw ShotMediaStoreError.ioFailed("failed to remove \(url.lastPathComponent)")
        }
    }

    private static func copyVideoAtomicallyAndHash(
        from sourceURL: URL,
        to destinationURL: URL
    ) throws -> (sizeBytes: Int64, sha256: String) {
        try ensureNotSymlink(sourceURL)
        try ensureNotSymlink(destinationURL)

        let srcFd = open(sourceURL.path, O_RDONLY | O_NOFOLLOW)
        if srcFd < 0 {
            if errno == ELOOP {
                throw ShotMediaStoreError.symlinkDetected(sourceURL.lastPathComponent)
            }
            throw ShotMediaStoreError.invalidSourceFile(sourceURL.lastPathComponent)
        }
        defer { _ = close(srcFd) }

        var srcStat = stat()
        guard fstat(srcFd, &srcStat) == 0, (srcStat.st_mode & S_IFMT) == S_IFREG else {
            throw ShotMediaStoreError.invalidSourceFile(sourceURL.lastPathComponent)
        }

        let samePath = sourceURL.standardizedFileURL == destinationURL.standardizedFileURL
        var hasher = SHA256()
        var totalBytes: Int64 = 0
        var buffer = [UInt8](repeating: 0, count: 65_536)

        if samePath {
            while true {
                let count = buffer.withUnsafeMutableBytes { rawBuffer in
                    read(srcFd, rawBuffer.baseAddress, rawBuffer.count)
                }
                if count > 0 {
                    hasher.update(data: buffer[0..<count])
                    totalBytes += Int64(count)
                } else if count == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    throw ShotMediaStoreError.ioFailed("failed reading \(sourceURL.lastPathComponent)")
                }
            }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return (totalBytes, hex)
        }

        let parentURL = destinationURL.deletingLastPathComponent()
        let tempURL = parentURL.appendingPathComponent(".\(destinationURL.lastPathComponent).\(UUID().uuidString).tmp")
        let tempPath = tempURL.path
        let dstFd = open(tempPath, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard dstFd >= 0 else {
            throw ShotMediaStoreError.ioFailed("failed creating temp video file")
        }

        var succeeded = true
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(srcFd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                hasher.update(data: buffer[0..<count])
                totalBytes += Int64(count)
                var written = 0
                while written < count {
                    let w = buffer.withUnsafeBytes { rawBuffer -> Int in
                        guard let base = rawBuffer.baseAddress else { return -1 }
                        return write(dstFd, base.advanced(by: written), count - written)
                    }
                    if w > 0 {
                        written += w
                    } else if w == -1 && errno == EINTR {
                        continue
                    } else {
                        succeeded = false
                        break
                    }
                }
                if !succeeded { break }
            } else if count == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                succeeded = false
                break
            }
        }

        let synced = succeeded && DurableFileStore.syncDescriptor(dstFd)
        let closed = close(dstFd) == 0
        guard succeeded && synced && closed else {
            unlink(tempPath)
            throw ShotMediaStoreError.ioFailed("failed syncing video clip to disk")
        }

        do {
            try ensureNotSymlink(destinationURL)
        } catch {
            unlink(tempPath)
            throw error
        }

        guard rename(tempPath, destinationURL.path) == 0 else {
            unlink(tempPath)
            throw ShotMediaStoreError.ioFailed("failed atomically moving video clip into place")
        }

        guard DurableFileStore.syncDirectory(at: parentURL) else {
            throw ShotMediaStoreError.ioFailed("failed syncing shot_media directory")
        }

        let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return (totalBytes, hex)
    }

    private static func extractKeyframeShotId(from fileName: String) -> String? {
        if fileName.hasSuffix(keyframeSheetSuffix) {
            let candidate = String(fileName.dropLast(keyframeSheetSuffix.count))
            return ShotHistoryStore.isValidShotId(candidate) ? candidate : nil
        }
        guard fileName.hasSuffix(keyframeFileExtension) else { return nil }
        let stem = String(fileName.dropLast(keyframeFileExtension.count))
        guard let markerRange = stem.range(of: keyframeDetailMarker, options: .backwards) else {
            return nil
        }
        let indexPart = stem[markerRange.upperBound...]
        guard !indexPart.isEmpty,
              indexPart.allSatisfy(\.isASCII),
              indexPart.allSatisfy(\.isNumber) else {
            return nil
        }
        let candidate = String(stem[..<markerRange.lowerBound])
        return ShotHistoryStore.isValidShotId(candidate) ? candidate : nil
    }
}
