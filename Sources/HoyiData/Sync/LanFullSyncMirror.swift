import CryptoKit
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Manifest Entry & Errors

/// Metadata entry for a single allowlisted file inside the LAN full-sync mirror directory.
public struct LanFullSyncFileEntry: Codable, Equatable, Hashable, Sendable {
    public let path: String
    public let sizeBytes: Int
    public let sha256: String

    public init(path: String, sizeBytes: Int, sha256: String) {
        self.path = path
        self.sizeBytes = max(0, sizeBytes)
        self.sha256 = sha256.lowercased()
    }
}

public enum LanFullSyncMirrorError: Error, Equatable, Sendable {
    case mockSandboxForbidden
    case invalidRelativePath(String)
    case symlinkDetected(String)
    case payloadTooLarge(path: String, maxBytes: Int)
    case fileNotFound(String)
    case invalidUploadId(String)
    case chunkOffsetMismatch(expected: Int, actual: Int)
    case totalBytesMismatch(expected: Int, actual: Int)
    case checksumMismatch(path: String)
    case ioError(String)
}

// MARK: - Strict Relative-Path Allowlist

/// Enforces the closed allowlist of relative sync paths permitted over LAN full-sync HTTP endpoints:
/// - `devices/<validDeviceId>/<8 allowed json files>` (`<= 16 MiB`)
/// - `shots/<validShotId>.json` (`<= 16 MiB`)
/// - `shots/<validShotId>.tsv` (`<= ShotHistoryStore.maxSampleFileBytes`)
/// - `assets/bg-<64-hex>.jpg` (`<= 16 MiB`)
///
/// Rejects path traversal (`..`), leading/trailing slashes, backslashes, control chars, hidden files,
/// and arbitrary filenames.
public enum LanFullSyncPathValidator {
    public static let allowedDeviceFileNames: Set<String> = [
        CloudDriveSyncSpec.curvesFileName,
        CloudDriveSyncSpec.sequencesFileName,
        CloudDriveSyncSpec.journalFileName,
        CloudDriveSyncSpec.shotReviewsFileName,
        CloudDriveSyncSpec.prefsFileName,
        CloudDriveSyncSpec.beansFileName,
        CloudDriveSyncSpec.aiSessionsFileName,
        CloudDriveSyncSpec.aiReportsFileName,
    ]

    private static let uploadIdRegex = try! NSRegularExpression(pattern: #"\A[A-Za-z0-9_-]{8,96}\z"#)

    public static func isValidUploadId(_ uploadId: String) -> Bool {
        guard !uploadId.isEmpty, !uploadId.contains("\n"), !uploadId.contains("\r") else { return false }
        let range = NSRange(uploadId.startIndex..<uploadId.endIndex, in: uploadId)
        return uploadIdRegex.firstMatch(in: uploadId, options: [], range: range) != nil
    }

    /// Returns the maximum permitted byte size for `relativePath`, or `nil` if the path is disallowed.
    public static func maxBytes(for relativePath: String) -> Int? {
        guard !relativePath.isEmpty,
              !relativePath.hasPrefix("/"),
              !relativePath.hasSuffix("/"),
              !relativePath.contains("\\"),
              !relativePath.contains(".."),
              !relativePath.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }

        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && CloudDriveSyncSpec.isSafePathComponent($0) }) else {
            return nil
        }

        if parts.count == 3 && parts[0] == CloudDriveSyncSpec.devicesDirectoryName {
            let deviceId = parts[1]
            let fileName = parts[2]
            guard CloudDriveSyncSpec.isValidDeviceId(deviceId),
                  allowedDeviceFileNames.contains(fileName) else {
                return nil
            }
            return CloudDriveSyncSpec.maxJsonFileBytes
        }

        if parts.count == 2 && parts[0] == CloudDriveSyncSpec.shotsDirectoryName {
            let fileName = parts[1]
            if fileName.hasSuffix(".json") {
                let shotId = String(fileName.dropLast(".json".count))
                return ShotHistoryStore.isValidShotId(shotId) ? CloudDriveSyncSpec.maxJsonFileBytes : nil
            }
            if fileName.hasSuffix(".tsv") {
                let shotId = String(fileName.dropLast(".tsv".count))
                return ShotHistoryStore.isValidShotId(shotId) ? CloudDriveSyncSpec.maxSampleFileBytes : nil
            }
            return nil
        }

        if parts.count == 2 && parts[0] == CloudDriveSyncSpec.assetsDirectoryName {
            let fileName = parts[1]
            guard CloudDriveSyncSpec.extractWallpaperAssetSha256(from: fileName) != nil else {
                return nil
            }
            return CloudDriveSyncSpec.maxWallpaperBytes
        }

        return nil
    }

    public static func isAllowed(_ relativePath: String) -> Bool {
        maxBytes(for: relativePath) != nil
    }
}

// MARK: - Private Backup-Excluded Mirror Store

/// Manages `<sandbox.rootDirectory>/lan-full-sync-mirror/` (`0700`, excluded from backup ZIPs)
/// with symlink-resistant POSIX reads, cached SHA-256 manifest indexing, and chunked upload
/// staging + atomic SHA-256 verified commits.
public actor LanFullSyncMirrorStore {
    public static let mirrorDirectoryName = "lan-full-sync-mirror"
    public static let stagingDirectoryName = ".staging"
    public static let staleUploadTTLMs: Int64 = 10 * 60 * 1_000
    public static let maxActiveStagedUploads = 64

    public let sandbox: StorageSandbox
    public nonisolated var mirrorRootURL: URL {
        sandbox.rootDirectory
            .appendingPathComponent(Self.mirrorDirectoryName, isDirectory: true)
            .standardizedFileURL
    }

    private var stagingDirURL: URL {
        mirrorRootURL.appendingPathComponent(Self.stagingDirectoryName, isDirectory: true)
    }

    private struct CachedHashEntry: Sendable {
        let sizeBytes: Int
        let mtimeSec: Int64
        let mtimeNsec: Int64
        let sha256: String
    }

    private struct StagedUpload: Sendable {
        let uploadId: String
        let relativePath: String
        let totalBytes: Int
        let expectedSha256: String
        let tempURL: URL
        var bytesWritten: Int
        var hasher: SHA256
        var updatedAtMs: Int64
    }

    private let nowMs: @Sendable () -> Int64
    private var hashCache: [String: CachedHashEntry] = [:]
    private var stagedUploads: [String: StagedUpload] = [:]

    public init(
        sandbox: StorageSandbox,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.sandbox = sandbox
        self.nowMs = nowMs
    }

    /// Creates `<sandbox.rootDirectory>/lan-full-sync-mirror/` (`0700`, excluded from backup)
    /// and canonical `shots/`, `devices/`, `assets/`, `.staging/` subdirectories.
    public func prepareMirrorDirectory() throws {
        guard sandbox.mode == .live else {
            throw LanFullSyncMirrorError.mockSandboxForbidden
        }
        try sandbox.prepareDirectories()
        try ensurePrivateDirectory(mirrorRootURL, excludeFromBackup: true)
        try ensurePrivateDirectory(mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.shotsDirectoryName, isDirectory: true), excludeFromBackup: false)
        try ensurePrivateDirectory(mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.devicesDirectoryName, isDirectory: true), excludeFromBackup: false)
        try ensurePrivateDirectory(mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.assetsDirectoryName, isDirectory: true), excludeFromBackup: false)
        try ensurePrivateDirectory(stagingDirURL, excludeFromBackup: false)
    }

    /// Returns a deterministic, sorted manifest of all allowlisted regular files currently in the mirror.
    public func listFiles() throws -> [LanFullSyncFileEntry] {
        try prepareMirrorDirectory()
        pruneStaleStagingLocked()

        var entries: [LanFullSyncFileEntry] = []
        var activePaths = Set<String>()

        // 1. devices/<deviceId>/<allowed>.json
        let devicesDir = mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.devicesDirectoryName, isDirectory: true)
        let deviceSubdirs = try safeDirectoryChildren(at: devicesDir)
        var scannedDevices = 0
        for deviceName in deviceSubdirs.sorted() {
            guard CloudDriveSyncSpec.isValidDeviceId(deviceName) else { continue }
            let deviceURL = devicesDir.appendingPathComponent(deviceName, isDirectory: true)
            try rejectSymlinkIfPresent(at: deviceURL)
            guard isDirectoryNoFollow(at: deviceURL) else { continue }
            scannedDevices += 1
            if scannedDevices > CloudDriveSyncSpec.maxDeviceDirectories { break }

            let files = try safeDirectoryChildren(at: deviceURL)
            for fileName in files.sorted() {
                let relPath = "\(CloudDriveSyncSpec.devicesDirectoryName)/\(deviceName)/\(fileName)"
                guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relPath) else { continue }
                let fileURL = deviceURL.appendingPathComponent(fileName)
                if let entry = try inspectRegularFile(relativePath: relPath, fileURL: fileURL, maxBytes: maxBytes) {
                    entries.append(entry)
                    activePaths.insert(relPath)
                }
            }
        }

        // 2. shots/<shotId>.(json|tsv)
        let shotsDir = mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.shotsDirectoryName, isDirectory: true)
        let shotFiles = try safeDirectoryChildren(at: shotsDir)
        var shotCount = 0
        for fileName in shotFiles.sorted() {
            let relPath = "\(CloudDriveSyncSpec.shotsDirectoryName)/\(fileName)"
            guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relPath) else { continue }
            if fileName.hasSuffix(".json") {
                shotCount += 1
                if shotCount > CloudDriveSyncSpec.maxShotShards { break }
            }
            let fileURL = shotsDir.appendingPathComponent(fileName)
            if let entry = try inspectRegularFile(relativePath: relPath, fileURL: fileURL, maxBytes: maxBytes) {
                entries.append(entry)
                activePaths.insert(relPath)
            }
        }

        // 3. assets/bg-<64-hex>.jpg
        let assetsDir = mirrorRootURL.appendingPathComponent(CloudDriveSyncSpec.assetsDirectoryName, isDirectory: true)
        let assetFiles = try safeDirectoryChildren(at: assetsDir)
        for fileName in assetFiles.sorted() {
            let relPath = "\(CloudDriveSyncSpec.assetsDirectoryName)/\(fileName)"
            guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relPath) else { continue }
            let fileURL = assetsDir.appendingPathComponent(fileName)
            if let entry = try inspectRegularFile(relativePath: relPath, fileURL: fileURL, maxBytes: maxBytes) {
                entries.append(entry)
                activePaths.insert(relPath)
            }
        }

        // Prune stale cache keys
        if hashCache.count > activePaths.count {
            hashCache = hashCache.filter { activePaths.contains($0.key) }
        }

        return entries.sorted { $0.path < $1.path }
    }

    /// Reads an allowlisted file strictly without following symlinks and enforces its size cap.
    public func readFile(relativePath: String) throws -> (data: Data, sha256: String) {
        try prepareMirrorDirectory()
        guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relativePath) else {
            throw LanFullSyncMirrorError.invalidRelativePath(relativePath)
        }
        let targetURL = try resolveSafeFileURL(relativePath: relativePath, createParentDirectories: false)
        let data = try readRegularFileNoFollow(at: targetURL, relativePath: relativePath, maxBytes: maxBytes)
        let digest = CloudDriveSyncSpec.sha256Hex(data)
        return (data, digest)
    }

    /// Atomically writes a complete allowlisted file after validating size and optional SHA-256 digest.
    public func writeCompleteFile(
        relativePath: String,
        data: Data,
        expectedSha256: String? = nil
    ) throws {
        try prepareMirrorDirectory()
        guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relativePath) else {
            throw LanFullSyncMirrorError.invalidRelativePath(relativePath)
        }
        guard data.count <= maxBytes else {
            throw LanFullSyncMirrorError.payloadTooLarge(path: relativePath, maxBytes: maxBytes)
        }
        let computed = CloudDriveSyncSpec.sha256Hex(data)
        if let expectedSha256 {
            let normalized = expectedSha256.lowercased()
            guard CloudDriveSyncSpec.isValidSha256Hex(normalized), computed == normalized else {
                throw LanFullSyncMirrorError.checksumMismatch(path: relativePath)
            }
        }

        let targetURL = try resolveSafeFileURL(relativePath: relativePath, createParentDirectories: true)
        try rejectSymlinkIfPresent(at: targetURL)
        do {
            try data.write(to: targetURL, options: .atomic)
        } catch {
            throw LanFullSyncMirrorError.ioError(error.localizedDescription)
        }
        hashCache.removeValue(forKey: relativePath)
    }

    /// Stages a chunk of an upload into `.staging/<uploadId>.part` and atomically commits the file
    /// once `isFinal == true` and the full SHA-256 matches `expectedSha256`.
    /// Returns `true` when the final chunk was verified and committed.
    @discardableResult
    public func appendUploadChunk(
        uploadId: String,
        relativePath: String,
        offset: Int,
        totalBytes: Int,
        expectedSha256: String,
        isFinal: Bool,
        chunkData: Data
    ) throws -> Bool {
        try prepareMirrorDirectory()
        pruneStaleStagingLocked()

        guard LanFullSyncPathValidator.isValidUploadId(uploadId) else {
            throw LanFullSyncMirrorError.invalidUploadId(uploadId)
        }
        guard let maxBytes = LanFullSyncPathValidator.maxBytes(for: relativePath) else {
            throw LanFullSyncMirrorError.invalidRelativePath(relativePath)
        }
        let normalizedSha = expectedSha256.lowercased()
        guard CloudDriveSyncSpec.isValidSha256Hex(normalizedSha) else {
            throw LanFullSyncMirrorError.checksumMismatch(path: relativePath)
        }
        guard totalBytes >= 0 && totalBytes <= maxBytes else {
            throw LanFullSyncMirrorError.payloadTooLarge(path: relativePath, maxBytes: maxBytes)
        }
        guard offset >= 0 && offset + chunkData.count <= totalBytes else {
            throw LanFullSyncMirrorError.totalBytesMismatch(expected: totalBytes, actual: offset + chunkData.count)
        }

        let now = nowMs()
        var staged: StagedUpload
        if offset == 0 {
            if let old = stagedUploads.removeValue(forKey: uploadId) {
                try? FileManager.default.removeItem(at: old.tempURL)
            }
            if stagedUploads.count >= Self.maxActiveStagedUploads,
               let oldest = stagedUploads.values.min(by: { $0.updatedAtMs < $1.updatedAtMs }) {
                stagedUploads.removeValue(forKey: oldest.uploadId)
                try? FileManager.default.removeItem(at: oldest.tempURL)
            }
            let tempURL = stagingDirURL.appendingPathComponent("\(uploadId).part")
            try? FileManager.default.removeItem(at: tempURL)
            FileManager.default.createFile(atPath: tempURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            staged = StagedUpload(
                uploadId: uploadId,
                relativePath: relativePath,
                totalBytes: totalBytes,
                expectedSha256: normalizedSha,
                tempURL: tempURL,
                bytesWritten: 0,
                hasher: SHA256(),
                updatedAtMs: now
            )
        } else {
            guard let existing = stagedUploads[uploadId],
                  existing.relativePath == relativePath,
                  existing.totalBytes == totalBytes,
                  existing.expectedSha256 == normalizedSha else {
                throw LanFullSyncMirrorError.chunkOffsetMismatch(expected: 0, actual: offset)
            }
            guard existing.bytesWritten == offset else {
                throw LanFullSyncMirrorError.chunkOffsetMismatch(expected: existing.bytesWritten, actual: offset)
            }
            staged = existing
        }

        if !chunkData.isEmpty {
            do {
                let handle = try FileHandle(forWritingTo: staged.tempURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: chunkData)
            } catch {
                discardStagedUpload(uploadId: uploadId, tempURL: staged.tempURL)
                throw LanFullSyncMirrorError.ioError(error.localizedDescription)
            }
            staged.hasher.update(data: chunkData)
            staged.bytesWritten += chunkData.count
        }
        staged.updatedAtMs = now

        guard isFinal else {
            stagedUploads[uploadId] = staged
            return false
        }

        defer {
            stagedUploads.removeValue(forKey: uploadId)
        }

        guard staged.bytesWritten == totalBytes else {
            try? FileManager.default.removeItem(at: staged.tempURL)
            throw LanFullSyncMirrorError.totalBytesMismatch(expected: totalBytes, actual: staged.bytesWritten)
        }

        let digestHex = staged.hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digestHex == normalizedSha else {
            try? FileManager.default.removeItem(at: staged.tempURL)
            throw LanFullSyncMirrorError.checksumMismatch(path: relativePath)
        }

        let targetURL = try resolveSafeFileURL(relativePath: relativePath, createParentDirectories: true)
        try rejectSymlinkIfPresent(at: targetURL)
        do {
            _ = try FileManager.default.replaceItemAt(
                targetURL,
                withItemAt: staged.tempURL,
                backupItemName: nil,
                options: []
            )
        } catch {
            // Fallback atomic copy+replace if target does not yet exist on older FS semantics.
            do {
                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }
                try FileManager.default.moveItem(at: staged.tempURL, to: targetURL)
            } catch {
                try? FileManager.default.removeItem(at: staged.tempURL)
                throw LanFullSyncMirrorError.ioError(error.localizedDescription)
            }
        }
        hashCache.removeValue(forKey: relativePath)
        return true
    }

    public func clearStaging() {
        for staged in stagedUploads.values {
            try? FileManager.default.removeItem(at: staged.tempURL)
        }
        stagedUploads.removeAll()
        if let children = try? FileManager.default.contentsOfDirectory(at: stagingDirURL, includingPropertiesForKeys: nil) {
            for child in children {
                try? FileManager.default.removeItem(at: child)
            }
        }
    }

    // MARK: - Private Filesystem Helpers

    private func discardStagedUpload(uploadId: String, tempURL: URL) {
        stagedUploads.removeValue(forKey: uploadId)
        try? FileManager.default.removeItem(at: tempURL)
    }

    private func pruneStaleStagingLocked() {
        let now = nowMs()
        var expiredIds: [String] = []
        for (id, staged) in stagedUploads where now - staged.updatedAtMs > Self.staleUploadTTLMs {
            try? FileManager.default.removeItem(at: staged.tempURL)
            expiredIds.append(id)
        }
        for id in expiredIds {
            stagedUploads.removeValue(forKey: id)
        }
    }

    private func ensurePrivateDirectory(_ url: URL, excludeFromBackup: Bool) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw LanFullSyncMirrorError.symlinkDetected(url.lastPathComponent)
            }
            if (st.st_mode & S_IFMT) != S_IFDIR {
                throw LanFullSyncMirrorError.ioError("\(url.lastPathComponent) is not a directory")
            }
        } else {
            do {
                try FileManager.default.createDirectory(
                    at: url,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            } catch {
                throw LanFullSyncMirrorError.ioError(error.localizedDescription)
            }
            _ = chmod(url.path, S_IRWXU)
        }
        if excludeFromBackup {
            var mutableURL = url
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(values)
        }
    }

    private func safeDirectoryChildren(at dirURL: URL) throws -> [String] {
        try rejectSymlinkIfPresent(at: dirURL)
        guard isDirectoryNoFollow(at: dirURL) else { return [] }
        do {
            let children = try FileManager.default.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: nil
            )
            return children.map(\.lastPathComponent).filter { !$0.hasPrefix(".") }
        } catch {
            throw LanFullSyncMirrorError.ioError(error.localizedDescription)
        }
    }

    private func resolveSafeFileURL(relativePath: String, createParentDirectories: Bool) throws -> URL {
        let components = relativePath.split(separator: "/").map(String.init)
        var current = mirrorRootURL
        try rejectSymlinkIfPresent(at: current)

        for idx in 0..<(components.count - 1) {
            current = current.appendingPathComponent(components[idx], isDirectory: true)
            if createParentDirectories {
                try ensurePrivateDirectory(current, excludeFromBackup: false)
            } else {
                try rejectSymlinkIfPresent(at: current)
            }
        }

        let fileURL = current.appendingPathComponent(components[components.count - 1], isDirectory: false)
            .standardizedFileURL
        let rootPrefix = mirrorRootURL.path.hasSuffix("/") ? mirrorRootURL.path : mirrorRootURL.path + "/"
        guard fileURL.path.hasPrefix(rootPrefix) else {
            throw LanFullSyncMirrorError.invalidRelativePath(relativePath)
        }
        try rejectSymlinkIfPresent(at: fileURL)
        return fileURL
    }

    private func inspectRegularFile(
        relativePath: String,
        fileURL: URL,
        maxBytes: Int
    ) throws -> LanFullSyncFileEntry? {
        var st = stat()
        guard lstat(fileURL.path, &st) == 0 else { return nil }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            throw LanFullSyncMirrorError.symlinkDetected(relativePath)
        }
        guard mode == S_IFREG else { return nil }
        let size = Int(st.st_size)
        guard size >= 0 && size <= maxBytes else {
            throw LanFullSyncMirrorError.payloadTooLarge(path: relativePath, maxBytes: maxBytes)
        }

        #if canImport(Darwin)
        let mtimeSec = Int64(st.st_mtimespec.tv_sec)
        let mtimeNsec = Int64(st.st_mtimespec.tv_nsec)
        #else
        let mtimeSec = Int64(st.st_mtim.tv_sec)
        let mtimeNsec = Int64(st.st_mtim.tv_nsec)
        #endif

        if let cached = hashCache[relativePath],
           cached.sizeBytes == size,
           cached.mtimeSec == mtimeSec,
           cached.mtimeNsec == mtimeNsec {
            return LanFullSyncFileEntry(path: relativePath, sizeBytes: size, sha256: cached.sha256)
        }

        let data = try readRegularFileNoFollow(at: fileURL, relativePath: relativePath, maxBytes: maxBytes)
        let digest = CloudDriveSyncSpec.sha256Hex(data)
        hashCache[relativePath] = CachedHashEntry(
            sizeBytes: data.count,
            mtimeSec: mtimeSec,
            mtimeNsec: mtimeNsec,
            sha256: digest
        )
        return LanFullSyncFileEntry(path: relativePath, sizeBytes: data.count, sha256: digest)
    }

    private func readRegularFileNoFollow(
        at url: URL,
        relativePath: String,
        maxBytes: Int
    ) throws -> Data {
        try rejectSymlinkIfPresent(at: url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            let err = errno
            if err == ENOENT { throw LanFullSyncMirrorError.fileNotFound(relativePath) }
            if err == ELOOP { throw LanFullSyncMirrorError.symlinkDetected(relativePath) }
            throw LanFullSyncMirrorError.ioError("open(\(relativePath)) failed: errno \(err)")
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw LanFullSyncMirrorError.ioError("fstat(\(relativePath)) failed")
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw LanFullSyncMirrorError.invalidRelativePath(relativePath)
        }
        guard st.st_size >= 0 && Int64(st.st_size) <= Int64(maxBytes) else {
            throw LanFullSyncMirrorError.payloadTooLarge(path: relativePath, maxBytes: maxBytes)
        }

        var data = Data()
        data.reserveCapacity(Int(st.st_size))
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                read(fd, rawBuffer.baseAddress, rawBuffer.count)
            }
            if count > 0 {
                guard data.count + count <= maxBytes else {
                    throw LanFullSyncMirrorError.payloadTooLarge(path: relativePath, maxBytes: maxBytes)
                }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw LanFullSyncMirrorError.ioError("read(\(relativePath)) failed: errno \(errno)")
            }
        }
    }

    private func rejectSymlinkIfPresent(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw LanFullSyncMirrorError.symlinkDetected(url.lastPathComponent)
        }
    }

    private func isDirectoryNoFollow(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }
}
