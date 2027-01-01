import CryptoKit
import Foundation
import HoyiSession
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if canImport(zlib)
import zlib
#endif

internal struct AppBackupRestoreHooks: Sendable {
    let writeData: @Sendable (URL, Data) -> Bool
    let removeFile: @Sendable (URL) -> Bool

    static let live = AppBackupRestoreHooks(
        writeData: { url, data in DurableFileStore.writeAtomicDurable(data: data, to: url) },
        removeFile: { url in DurableFileStore.removeDurable(at: url) }
    )
}

/// Bidirectional Android-compatible `openhoyi-app-backup` (`schemaVersion = 1`) engine
/// with self-contained streaming `zlib` ZIP codec, full pre-restore verification,
/// full-snapshot transactional rollback, symlink rejection, and 5-copy auto-backup rotation.
public actor AppBackupEngine {
    private static let historyFileName = "entries_v1.tsv"
    private static let timingSidecarFileName = "machine_timing_evidence_v1.tsv"

    private struct SandboxSnapshot: Sendable {
        var coreFiles: [String: Data]
        var shotSamples: [String: Data]
        var wallpapers: [String: Data]
        var preferenceFiles: [String: Data]
        var historyFileBytes: Data?
        var timingFileBytes: Data?
    }

    private struct ExportSnapshot: Sendable {
        var coreFiles: [String: Data]
        var shotSamples: [String: Data]
        var activeWallpaperId: String?
        var activeWallpaperBytes: Data?
        var preferences: [String: [String: PreferenceValue]]
    }

    private struct TargetRestoreData: Sendable {
        var manifest: AppBackupManifest
        var coreFiles: [String: Data]
        var shotSamples: [String: Data]
        var wallpaperId: String?
        var wallpaperBytes: Data?
        var preferenceFiles: [String: Data]
        var shotHistorySnapshot: ShotHistoryStore.BackupTSVSnapshot
    }

    public let sandbox: StorageSandbox
    private let preferencesStore: PreferencesStore
    private let shotHistoryStore: ShotHistoryStore?
    private let nowMs: @Sendable () -> Int64
    private let restoreHooks: AppBackupRestoreHooks

    public init(
        sandbox: StorageSandbox,
        preferencesStore: PreferencesStore? = nil,
        shotHistoryStore: ShotHistoryStore? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) }
    ) {
        self.init(
            sandbox: sandbox,
            preferencesStore: preferencesStore,
            shotHistoryStore: shotHistoryStore,
            nowMs: nowMs,
            restoreHooks: .live
        )
    }

    internal init(
        sandbox: StorageSandbox,
        preferencesStore: PreferencesStore? = nil,
        shotHistoryStore: ShotHistoryStore? = nil,
        nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1_000) },
        restoreHooks: AppBackupRestoreHooks
    ) {
        self.sandbox = sandbox
        self.preferencesStore = preferencesStore ?? PreferencesStore(sandbox: sandbox)
        self.shotHistoryStore = shotHistoryStore
        self.nowMs = nowMs
        self.restoreHooks = restoreHooks
    }

    public func summarizeCurrent() async throws -> AppBackupSummary {
        let snapshot = try await captureExportSnapshot()
        return await summarize(snapshot)
    }

    public func exportBackup(
        kind: AppBackupKind,
        appInfo: AppBackupAppInfo,
        to destinationURL: URL
    ) async throws -> AppBackupManifest {
        let targetURL = destinationURL.standardizedFileURL
        try BackupFS.rejectSymlinkIfPresent(at: targetURL)
        try BackupFS.rejectSymlinkIfPresent(at: targetURL.deletingLastPathComponent())

        let snapshot = try await captureExportSnapshot()
        var payloads: [String: Data] = [:]

        for name in AppBackupSpec.coreFiles {
            if let data = snapshot.coreFiles[name] {
                payloads["\(AppBackupSpec.filesPrefix)\(name)"] = data
            }
        }
        for (name, data) in snapshot.shotSamples {
            payloads["\(AppBackupSpec.shotSamplesPrefix)\(name)"] = data
        }
        if let wallpaperId = snapshot.activeWallpaperId, let wallpaperData = snapshot.activeWallpaperBytes {
            let fileName = try AppBackupSpec.wallpaperFileName(id: wallpaperId)
            payloads["\(AppBackupSpec.backgroundsPrefix)\(fileName)"] = wallpaperData
        }
        for name in AppBackupSpec.allPreferences {
            guard let entries = snapshot.preferences[name], !entries.isEmpty else { continue }
            let encoded = try PreferencesCodec.encode(entries)
            payloads["\(AppBackupSpec.prefsPrefix)\(name).json"] = encoded
        }

        let sortedPaths = payloads.keys.sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        guard sortedPaths.count + 1 <= AppBackupSpec.maxEntryCount else {
            throw AppBackupError.tooManyEntries
        }

        var manifestEntries: [AppBackupManifestEntry] = []
        manifestEntries.reserveCapacity(sortedPaths.count)
        var totalBytes: Int64 = 0
        for path in sortedPaths {
            guard AppBackupSpec.isAllowedArchivePath(path) else {
                throw AppBackupError.disallowedPath(path)
            }
            let data = payloads[path]!
            let size = Int64(data.count)
            guard size <= AppBackupSpec.maxEntryBytes else {
                throw AppBackupError.entryTooLarge(path: path)
            }
            guard totalBytes <= AppBackupSpec.maxArchiveUncompressedBytes - size else {
                throw AppBackupError.archiveTooLarge
            }
            totalBytes += size
            manifestEntries.append(AppBackupManifestEntry(path: path, size: size, sha256: sha256Hex(data)))
        }

        let createdAtMs = nowMs()
        let manifest = AppBackupManifest(
            schemaVersion: AppBackupSpec.schemaVersion,
            createdAtMs: createdAtMs,
            appInfo: appInfo,
            kind: kind,
            summary: await summarize(snapshot),
            entries: manifestEntries
        )
        let manifestData = try AppBackupSpec.encodeManifest(manifest)
        guard Int64(manifestData.count) <= AppBackupSpec.maxEntryBytes else {
            throw AppBackupError.entryTooLarge(path: AppBackupSpec.manifestPath)
        }

        try ZipArchiveCodec.write(
            to: targetURL,
            createdAtMs: createdAtMs,
            manifestData: manifestData,
            sortedPaths: sortedPaths,
            payloads: payloads
        )
        return manifest
    }

    public func inspectBackup(at archiveURL: URL) async throws -> AppBackupManifest {
        let verified = try await verifyArchive(at: archiveURL.standardizedFileURL, retainPayloads: false)
        return verified.manifest
    }

    public func restoreBackup(
        from archiveURL: URL,
        isDeviceOperationActive: Bool
    ) async throws -> AppBackupManifest {
        guard !isDeviceOperationActive else {
            throw AppBackupError.deviceOperationActive
        }

        let sourceURL = archiveURL.standardizedFileURL
        try assertManagedDirectoriesSafe()
        try assertManagedFilesNotSymlinks()

        // Full validation pass before capturing or mutating anything on disk.
        let target = try await verifyArchive(at: sourceURL, retainPayloads: true)

        // Capture complete pre-restore snapshot for byte-for-byte rollback.
        let previous = try captureSandboxSnapshot()
        let previousHistoryTSV = try await readCurrentShotHistoryTSV()

        do {
            try await applyRestore(target)
            return target.manifest
        } catch let failure {
            var rollbackErrors: [String] = []
            do {
                try await restorePreviousSnapshot(previous, previousHistoryTSV: previousHistoryTSV)
            } catch {
                rollbackErrors.append(String(describing: error))
            }
            if !rollbackErrors.isEmpty {
                throw AppBackupError.restoreFailed(
                    "restore failed (\(failure)); rollback also reported: \(rollbackErrors.joined(separator: "; "))"
                )
            }
            throw AppBackupError.restoreFailed("restore failed and rolled back cleanly: \(failure)")
        }
    }

    public nonisolated func pruneAutoBackups(
        in directory: URL,
        retention: Int = AppBackupSpec.autoBackupRetention
    ) throws -> [URL] {
        let dirURL = directory.standardizedFileURL
        var st = stat()
        guard lstat(dirURL.path, &st) == 0 else {
            if errno == ENOENT { return [] }
            throw AppBackupError.ioError("lstat failed for backup directory: \(errno)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw AppBackupError.symlinkDetected(dirURL.path)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw AppBackupError.ioError("backup path is not a directory: \(dirURL.path)")
        }

        let fm = FileManager.default
        let names = try fm.contentsOfDirectory(atPath: dirURL.path)
        var candidates: [AutoBackupFileEntry] = []
        for name in names {
            guard AppBackupSpec.isAutoBackupFileName(name) else { continue }
            let fileURL = dirURL.appendingPathComponent(name)
            var fileStat = stat()
            guard lstat(fileURL.path, &fileStat) == 0 else { continue }
            guard (fileStat.st_mode & S_IFMT) == S_IFREG else { continue }
            let modMs = Int64(fileStat.st_mtimespec.tv_sec) * 1_000
                + Int64(fileStat.st_mtimespec.tv_nsec) / 1_000_000
            candidates.append(AutoBackupFileEntry(id: name, name: name, lastModifiedMs: modMs))
        }

        let toPrune = AppBackupSpec.filesToPrune(candidates, keepCount: retention)
        var deleted: [URL] = []
        for entry in toPrune {
            let target = dirURL.appendingPathComponent(entry.name)
            guard BackupFS.isRegularFileNoFollow(at: target) else { continue }
            if DurableFileStore.removeDurable(at: target) {
                deleted.append(target)
            }
        }
        return deleted
    }

    // MARK: - Verification Pipeline

    private func verifyArchive(at url: URL, retainPayloads: Bool) async throws -> TargetRestoreData {
        let reader = try ZipArchiveCodec.openAndValidate(url: url)
        defer { reader.close() }

        guard let manifestEntry = reader.manifestEntry else {
            throw AppBackupError.invalidArchive("missing manifest.json")
        }
        let manifestResult = try reader.extractEntry(manifestEntry, currentTotalBytes: 0)
        var totalBytes = manifestResult.uncompressedBytes
        let manifest = try AppBackupSpec.decodeManifest(manifestResult.data)

        // Ensure archive entry set matches manifest declaration 1-to-1 and all paths are whitelisted.
        for entry in reader.payloadEntries {
            guard AppBackupSpec.isAllowedArchivePath(entry.name) else {
                throw AppBackupError.disallowedPath(entry.name)
            }
        }
        let payloadEntriesByPath = Dictionary(
            uniqueKeysWithValues: reader.payloadEntries.map { ($0.name, $0) }
        )
        guard manifest.entries.count == payloadEntriesByPath.count else {
            throw AppBackupError.invalidArchive("manifest entry count mismatch")
        }

        var declaredPaths = Set<String>()
        declaredPaths.reserveCapacity(manifest.entries.count)
        var wallpaperPaths: [String] = []

        for declared in manifest.entries {
            guard AppBackupSpec.isAllowedArchivePath(declared.path) else {
                throw AppBackupError.disallowedPath(declared.path)
            }
            guard declaredPaths.insert(declared.path).inserted else {
                throw AppBackupError.duplicateEntry(declared.path)
            }
            guard payloadEntriesByPath[declared.path] != nil else {
                throw AppBackupError.invalidArchive("missing archive entry declared by manifest: \(declared.path)")
            }
            if declared.path.hasPrefix(AppBackupSpec.backgroundsPrefix) {
                wallpaperPaths.append(declared.path)
            }
        }
        if wallpaperPaths.count > 1 {
            throw AppBackupError.multipleWallpapers
        }

        var coreFiles: [String: Data] = [:]
        var shotSamples: [String: Data] = [:]
        var preferenceFiles: [String: Data] = [:]
        var wallpaperId: String?
        var wallpaperBytes: Data?
        var shotHistorySnapshot = ShotHistoryStore.BackupTSVSnapshot(entriesTSV: "", timingEvidenceTSV: nil)

        for declared in manifest.entries {
            guard let entry = payloadEntriesByPath[declared.path] else {
                throw AppBackupError.invalidArchive("missing archive entry: \(declared.path)")
            }
            let extracted = try reader.extractEntry(entry, currentTotalBytes: totalBytes)
            totalBytes += extracted.uncompressedBytes
            guard extracted.uncompressedBytes == declared.size else {
                throw AppBackupError.sizeMismatch(path: declared.path)
            }
            guard extracted.sha256Hex == declared.sha256 else {
                throw AppBackupError.checksumMismatch(path: declared.path)
            }

            let data = extracted.data
            if declared.path.hasPrefix(AppBackupSpec.prefsPrefix) {
                let decoded: [String: PreferenceValue]
                do {
                    decoded = try PreferencesCodec.decode(data)
                } catch {
                    throw AppBackupError.invalidPreferences(path: declared.path, detail: String(describing: error))
                }
                let prefName = String(
                    declared.path
                        .dropFirst(AppBackupSpec.prefsPrefix.count)
                        .dropLast(".json".count)
                )
                if prefName == PreferenceGroup.shotHistory.rawValue {
                    shotHistorySnapshot = try await extractAndValidateShotHistoryBridge(from: decoded)
                }
                if retainPayloads {
                    preferenceFiles[prefName] = data
                }
            } else if declared.path.hasPrefix(AppBackupSpec.shotSamplesPrefix) {
                let fileName = String(declared.path.dropFirst(AppBackupSpec.shotSamplesPrefix.count))
                if fileName.hasPrefix("stage-markers-"), data.count > ShotHistoryStore.maxSampleFileBytes {
                    throw AppBackupError.entryTooLarge(path: declared.path)
                }
                if retainPayloads {
                    shotSamples[fileName] = data
                }
            } else if declared.path.hasPrefix(AppBackupSpec.filesPrefix) {
                let fileName = String(declared.path.dropFirst(AppBackupSpec.filesPrefix.count))
                if AppBackupSpec.passthroughFileSet.contains(fileName) {
                    do {
                        try PassthroughDocumentValidator.validate(fileName: fileName, data: data)
                    } catch {
                        throw AppBackupError.invalidPassthroughDocument(
                            fileName: fileName,
                            detail: String(describing: error)
                        )
                    }
                }
                if retainPayloads {
                    coreFiles[fileName] = data
                }
            } else if declared.path.hasPrefix(AppBackupSpec.backgroundsPrefix) {
                let fileName = String(declared.path.dropFirst(AppBackupSpec.backgroundsPrefix.count))
                guard let id = AppBackupSpec.extractWallpaperId(fromFileName: fileName) else {
                    throw AppBackupError.disallowedPath(declared.path)
                }
                if retainPayloads {
                    wallpaperId = id
                    wallpaperBytes = data
                }
            }
        }

        return TargetRestoreData(
            manifest: manifest,
            coreFiles: coreFiles,
            shotSamples: shotSamples,
            wallpaperId: wallpaperId,
            wallpaperBytes: wallpaperBytes,
            preferenceFiles: preferenceFiles,
            shotHistorySnapshot: shotHistorySnapshot
        )
    }

    private func extractAndValidateShotHistoryBridge(
        from entries: [String: PreferenceValue]
    ) async throws -> ShotHistoryStore.BackupTSVSnapshot {
        let entriesTSV: String
        if let rawEntries = entries[ShotHistoryStore.entriesBackupKey] {
            guard case .string(let text) = rawEntries else {
                throw AppBackupError.invalidShotHistory("\(ShotHistoryStore.entriesBackupKey) must be a string")
            }
            entriesTSV = text
        } else {
            entriesTSV = ""
        }

        let timingTSV: String?
        if let rawTiming = entries[ShotHistoryStore.timingEvidenceBackupKey] {
            guard case .string(let text) = rawTiming else {
                throw AppBackupError.invalidShotHistory("\(ShotHistoryStore.timingEvidenceBackupKey) must be a string")
            }
            timingTSV = text
        } else {
            timingTSV = nil
        }

        let snapshot = ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: entriesTSV,
            timingEvidenceTSV: timingTSV
        )
        // Validate in an isolated temporary directory without touching live state.
        let tempDir = try BackupFS.makeTemporaryPrivateDirectory(prefix: "openhoyi-backup-validate")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let histDir = tempDir.appendingPathComponent("history", isDirectory: true)
        let sampDir = tempDir.appendingPathComponent("samples", isDirectory: true)
        try BackupFS.ensurePrivateDirectory(at: histDir)
        try BackupFS.ensurePrivateDirectory(at: sampDir)
        do {
            let validatorStore = try ShotHistoryStore(historyDirectory: histDir, samplesDirectory: sampDir)
            try await validatorStore.importBackupTSV(snapshot)
        } catch {
            throw AppBackupError.invalidShotHistory(String(describing: error))
        }
        return snapshot
    }

    // MARK: - Snapshot Capture, Apply & Rollback

    private func captureExportSnapshot() async throws -> ExportSnapshot {
        try assertManagedDirectoriesSafe()
        try assertManagedFilesNotSymlinks()

        var coreFiles: [String: Data] = [:]
        for name in AppBackupSpec.coreFiles {
            let url = sandbox.filesDirectory.appendingPathComponent(name)
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) {
                coreFiles[name] = data
            }
        }

        let shotSamples = try readAllowedShotSamples()

        var preferences: [String: [String: PreferenceValue]] = [:]
        for name in AppBackupSpec.allPreferences {
            let url = sandbox.preferencesDirectory.appendingPathComponent("\(name).json")
            guard let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) else {
                preferences[name] = [:]
                continue
            }
            do {
                preferences[name] = try PreferencesCodec.decode(data)
            } catch {
                throw AppBackupError.invalidPreferences(path: "prefs/\(name).json", detail: String(describing: error))
            }
        }

        // Bridge live ShotHistoryStore TSVs into prefs/shot_history.json.
        let historyTSV = try await readCurrentShotHistoryTSV()
        var shotHistoryPrefs = preferences[PreferenceGroup.shotHistory.rawValue] ?? [:]
        if !historyTSV.entriesTSV.isEmpty {
            shotHistoryPrefs[ShotHistoryStore.entriesBackupKey] = .string(historyTSV.entriesTSV)
        } else {
            shotHistoryPrefs.removeValue(forKey: ShotHistoryStore.entriesBackupKey)
        }
        if let timing = historyTSV.timingEvidenceTSV {
            shotHistoryPrefs[ShotHistoryStore.timingEvidenceBackupKey] = .string(timing)
        } else {
            shotHistoryPrefs.removeValue(forKey: ShotHistoryStore.timingEvidenceBackupKey)
        }
        preferences[PreferenceGroup.shotHistory.rawValue] = shotHistoryPrefs

        // Export at most one active wallpaper image matching page_background pointer.
        var activeId: String?
        var activeBytes: Data?
        if case .string(let pointer)? = preferences[PreferenceGroup.pageBackground.rawValue]?[AppBackupSpec.backgroundPointerKey],
           let photoId = AppBackupSpec.extractActivePhotoId(fromPageBackgroundPointer: pointer) {
            let fileName = try AppBackupSpec.wallpaperFileName(id: photoId)
            let url = sandbox.backgroundsDirectory.appendingPathComponent(fileName)
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) {
                activeId = photoId
                activeBytes = data
            }
        }

        return ExportSnapshot(
            coreFiles: coreFiles,
            shotSamples: shotSamples,
            activeWallpaperId: activeId,
            activeWallpaperBytes: activeBytes,
            preferences: preferences
        )
    }

    private func captureSandboxSnapshot() throws -> SandboxSnapshot {
        try assertManagedDirectoriesSafe()
        try assertManagedFilesNotSymlinks()

        var coreFiles: [String: Data] = [:]
        for name in AppBackupSpec.coreFiles {
            let url = sandbox.filesDirectory.appendingPathComponent(name)
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) {
                coreFiles[name] = data
            }
        }

        let shotSamples = try readAllowedShotSamples()
        let wallpapers = try readManagedWallpapers()

        var prefFiles: [String: Data] = [:]
        for name in AppBackupSpec.allPreferences {
            let url = sandbox.preferencesDirectory.appendingPathComponent("\(name).json")
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) {
                prefFiles[name] = data
            }
        }

        let historyBytes = try BackupFS.readRegularFileNoFollow(
            at: sandbox.historyDirectory.appendingPathComponent(Self.historyFileName),
            maxBytes: AppBackupSpec.maxEntryBytes
        )
        let timingBytes = try BackupFS.readRegularFileNoFollow(
            at: sandbox.historyDirectory.appendingPathComponent(Self.timingSidecarFileName),
            maxBytes: AppBackupSpec.maxEntryBytes
        )

        return SandboxSnapshot(
            coreFiles: coreFiles,
            shotSamples: shotSamples,
            wallpapers: wallpapers,
            preferenceFiles: prefFiles,
            historyFileBytes: historyBytes,
            timingFileBytes: timingBytes
        )
    }

    private func applyRestore(_ target: TargetRestoreData) async throws {
        try BackupFS.ensurePrivateDirectory(at: sandbox.rootDirectory)
        try BackupFS.ensurePrivateDirectory(at: sandbox.filesDirectory)
        try BackupFS.ensurePrivateDirectory(at: sandbox.samplesDirectory)
        try BackupFS.ensurePrivateDirectory(at: sandbox.backgroundsDirectory)
        try BackupFS.ensurePrivateDirectory(at: sandbox.preferencesDirectory)
        try BackupFS.ensurePrivateDirectory(at: sandbox.historyDirectory)

        // 1. Core files (11)
        for name in AppBackupSpec.coreFiles {
            let url = sandbox.filesDirectory.appendingPathComponent(name)
            try BackupFS.rejectSymlinkIfPresent(at: url)
            if let bytes = target.coreFiles[name] {
                guard restoreHooks.writeData(url, bytes) else {
                    throw AppBackupError.ioError("failed to write core file: \(name)")
                }
            } else {
                guard restoreHooks.removeFile(url) else {
                    throw AppBackupError.ioError("failed to remove core file: \(name)")
                }
            }
        }

        // 2. Shot samples (only allowed sample filenames)
        try replaceAllowedShotSamples(with: target.shotSamples)

        // 3. Active wallpaper (only `image-<uuid>.jpg`; never touches `draft-*.jpg`)
        var targetWallpaperName: String?
        if let wallpaperId = target.wallpaperId, let wallpaperBytes = target.wallpaperBytes {
            let fileName = try AppBackupSpec.wallpaperFileName(id: wallpaperId)
            let url = sandbox.backgroundsDirectory.appendingPathComponent(fileName)
            try BackupFS.rejectSymlinkIfPresent(at: url)
            guard restoreHooks.writeData(url, wallpaperBytes) else {
                throw AppBackupError.ioError("failed to write active wallpaper")
            }
            targetWallpaperName = fileName
        }
        try removeOtherManagedWallpapers(keeping: targetWallpaperName)

        // 4. All 22 preference groups (clearing omitted groups)
        for name in AppBackupSpec.allPreferences {
            let url = sandbox.preferencesDirectory.appendingPathComponent("\(name).json")
            try BackupFS.rejectSymlinkIfPresent(at: url)
            if let bytes = target.preferenceFiles[name] {
                guard restoreHooks.writeData(url, bytes) else {
                    throw AppBackupError.ioError("failed to write preference group: \(name)")
                }
            } else {
                guard restoreHooks.removeFile(url) else {
                    throw AppBackupError.ioError("failed to clear preference group: \(name)")
                }
            }
        }

        // 5. ShotHistoryStore bridge (both in-memory store state if injected and durable TSV files)
        try await applyShotHistoryBridge(target.shotHistorySnapshot)
    }

    private func restorePreviousSnapshot(
        _ previous: SandboxSnapshot,
        previousHistoryTSV: ShotHistoryStore.BackupTSVSnapshot
    ) async throws {
        var firstError: Error?
        func record(_ error: Error) {
            if firstError == nil { firstError = error }
        }

        for name in AppBackupSpec.coreFiles {
            let url = sandbox.filesDirectory.appendingPathComponent(name)
            do {
                try BackupFS.rejectSymlinkIfPresent(at: url)
                if let bytes = previous.coreFiles[name] {
                    if !restoreHooks.writeData(url, bytes) {
                        record(AppBackupError.ioError("rollback failed writing core file: \(name)"))
                    }
                } else if !restoreHooks.removeFile(url) {
                    record(AppBackupError.ioError("rollback failed removing core file: \(name)"))
                }
            } catch {
                record(error)
            }
        }

        do {
            try replaceAllowedShotSamples(with: previous.shotSamples)
        } catch {
            record(error)
        }

        do {
            let existing = try readManagedWallpaperNames()
            for (name, bytes) in previous.wallpapers {
                let url = sandbox.backgroundsDirectory.appendingPathComponent(name)
                try BackupFS.rejectSymlinkIfPresent(at: url)
                if !restoreHooks.writeData(url, bytes) {
                    record(AppBackupError.ioError("rollback failed writing wallpaper: \(name)"))
                }
            }
            for name in existing where previous.wallpapers[name] == nil {
                let url = sandbox.backgroundsDirectory.appendingPathComponent(name)
                try BackupFS.rejectSymlinkIfPresent(at: url)
                if !restoreHooks.removeFile(url) {
                    record(AppBackupError.ioError("rollback failed removing wallpaper: \(name)"))
                }
            }
        } catch {
            record(error)
        }

        for name in AppBackupSpec.allPreferences {
            let url = sandbox.preferencesDirectory.appendingPathComponent("\(name).json")
            do {
                try BackupFS.rejectSymlinkIfPresent(at: url)
                if let bytes = previous.preferenceFiles[name] {
                    if !restoreHooks.writeData(url, bytes) {
                        record(AppBackupError.ioError("rollback failed writing pref: \(name)"))
                    }
                } else if !restoreHooks.removeFile(url) {
                    record(AppBackupError.ioError("rollback failed removing pref: \(name)"))
                }
            } catch {
                record(error)
            }
        }

        let hooks = restoreHooks
        let writeFile: @Sendable (Data, URL) -> Bool = { data, url in hooks.writeData(url, data) }
        let removeFile: @Sendable (URL) -> Bool = { url in hooks.removeFile(url) }
        let histURL = sandbox.historyDirectory.appendingPathComponent(Self.historyFileName)
        let timingURL = sandbox.historyDirectory.appendingPathComponent(Self.timingSidecarFileName)

        var historyImportSucceeded = false
        if let shotHistoryStore {
            do {
                try await shotHistoryStore.importBackupTSV(
                    previousHistoryTSV,
                    writeFile: writeFile,
                    removeFile: removeFile
                )
                historyImportSucceeded = true
            } catch {
                record(error)
            }
        }

        if historyImportSucceeded {
            // Preserve memory/disk consistency when importBackupTSV succeeded (including any
            // cold-restart downgrade of unsettled rows), while ensuring originally absent files
            // are removed instead of leaving 0-byte placeholders.
            if previous.historyFileBytes == nil {
                do {
                    try BackupFS.rejectSymlinkIfPresent(at: histURL)
                    if !restoreHooks.removeFile(histURL) {
                        record(AppBackupError.ioError("rollback failed removing shot history"))
                    }
                } catch {
                    record(error)
                }
            }
            if previous.timingFileBytes == nil {
                do {
                    try BackupFS.rejectSymlinkIfPresent(at: timingURL)
                    if !restoreHooks.removeFile(timingURL) {
                        record(AppBackupError.ioError("rollback failed removing timing sidecar"))
                    }
                } catch {
                    record(error)
                }
            }
        } else {
            // Independently restore exact pre-restore TSV bytes even if importBackupTSV threw
            // or no ShotHistoryStore instance was injected.
            do {
                try BackupFS.rejectSymlinkIfPresent(at: histURL)
                if let historyBytes = previous.historyFileBytes {
                    if !restoreHooks.writeData(histURL, historyBytes) {
                        record(AppBackupError.ioError("rollback failed writing shot history"))
                    }
                } else if !restoreHooks.removeFile(histURL) {
                    record(AppBackupError.ioError("rollback failed removing shot history"))
                }
            } catch {
                record(error)
            }
            do {
                try BackupFS.rejectSymlinkIfPresent(at: timingURL)
                if let timingBytes = previous.timingFileBytes {
                    if !restoreHooks.writeData(timingURL, timingBytes) {
                        record(AppBackupError.ioError("rollback failed writing timing sidecar"))
                    }
                } else if !restoreHooks.removeFile(timingURL) {
                    record(AppBackupError.ioError("rollback failed removing timing sidecar"))
                }
            } catch {
                record(error)
            }
        }

        if let firstError {
            throw firstError
        }
    }

    private func applyShotHistoryBridge(_ snapshot: ShotHistoryStore.BackupTSVSnapshot) async throws {
        let hooks = restoreHooks
        let writeFile: @Sendable (Data, URL) -> Bool = { data, url in hooks.writeData(url, data) }
        let removeFile: @Sendable (URL) -> Bool = { url in hooks.removeFile(url) }
        if let shotHistoryStore {
            try await shotHistoryStore.importBackupTSV(
                snapshot,
                writeFile: writeFile,
                removeFile: removeFile
            )
            return
        }
        let tempStore = try ShotHistoryStore(sandbox: sandbox)
        try await tempStore.importBackupTSV(
            snapshot,
            writeFile: writeFile,
            removeFile: removeFile
        )
    }

    private func readCurrentShotHistoryTSV() async throws -> ShotHistoryStore.BackupTSVSnapshot {
        if let shotHistoryStore {
            return try await shotHistoryStore.exportBackupTSV()
        }
        let histURL = sandbox.historyDirectory.appendingPathComponent(Self.historyFileName)
        let timingURL = sandbox.historyDirectory.appendingPathComponent(Self.timingSidecarFileName)
        let histData = try BackupFS.readRegularFileNoFollow(at: histURL, maxBytes: AppBackupSpec.maxEntryBytes)
        let timingData = try BackupFS.readRegularFileNoFollow(at: timingURL, maxBytes: AppBackupSpec.maxEntryBytes)
        return ShotHistoryStore.BackupTSVSnapshot(
            entriesTSV: histData.map { String(decoding: $0, as: UTF8.self) } ?? "",
            timingEvidenceTSV: timingData.map { String(decoding: $0, as: UTF8.self) }
        )
    }

    // MARK: - Sandbox File Helpers & Symlink Guards

    private func assertManagedDirectoriesSafe() throws {
        let dirs = [
            sandbox.rootDirectory,
            sandbox.filesDirectory,
            sandbox.samplesDirectory,
            sandbox.backgroundsDirectory,
            sandbox.preferencesDirectory,
            sandbox.historyDirectory,
        ]
        for dir in dirs {
            var st = stat()
            guard lstat(dir.path, &st) == 0 else {
                if errno == ENOENT { continue }
                throw AppBackupError.ioError("lstat failed for directory \(dir.lastPathComponent): \(errno)")
            }
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AppBackupError.symlinkDetected(dir.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AppBackupError.ioError("expected directory at \(dir.path)")
            }
        }
    }

    private func assertManagedFilesNotSymlinks() throws {
        for name in AppBackupSpec.coreFiles {
            try BackupFS.rejectSymlinkIfPresent(at: sandbox.filesDirectory.appendingPathComponent(name))
        }
        for name in AppBackupSpec.allPreferences {
            try BackupFS.rejectSymlinkIfPresent(at: sandbox.preferencesDirectory.appendingPathComponent("\(name).json"))
        }
        try BackupFS.rejectSymlinkIfPresent(at: sandbox.historyDirectory.appendingPathComponent(Self.historyFileName))
        try BackupFS.rejectSymlinkIfPresent(at: sandbox.historyDirectory.appendingPathComponent(Self.timingSidecarFileName))

        let fm = FileManager.default
        if BackupFS.directoryExists(at: sandbox.samplesDirectory),
           let names = try? fm.contentsOfDirectory(atPath: sandbox.samplesDirectory.path) {
            for name in names where AppBackupSpec.isAllowedShotSampleFileName(name) {
                try BackupFS.rejectSymlinkIfPresent(at: sandbox.samplesDirectory.appendingPathComponent(name))
            }
        }
        if BackupFS.directoryExists(at: sandbox.backgroundsDirectory),
           let names = try? fm.contentsOfDirectory(atPath: sandbox.backgroundsDirectory.path) {
            for name in names where AppBackupSpec.extractWallpaperId(fromFileName: name) != nil {
                try BackupFS.rejectSymlinkIfPresent(at: sandbox.backgroundsDirectory.appendingPathComponent(name))
            }
        }
    }

    private func readAllowedShotSamples() throws -> [String: Data] {
        guard BackupFS.directoryExists(at: sandbox.samplesDirectory) else { return [:] }
        let names = try FileManager.default.contentsOfDirectory(atPath: sandbox.samplesDirectory.path).sorted()
        var result: [String: Data] = [:]
        for name in names where AppBackupSpec.isAllowedShotSampleFileName(name) {
            let url = sandbox.samplesDirectory.appendingPathComponent(name)
            let maxBytes: Int64 = name.hasPrefix("stage-markers-")
                ? Int64(ShotHistoryStore.maxSampleFileBytes)
                : AppBackupSpec.maxEntryBytes
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: maxBytes) {
                result[name] = data
            }
        }
        return result
    }

    private func replaceAllowedShotSamples(with targetFiles: [String: Data]) throws {
        try BackupFS.ensurePrivateDirectory(at: sandbox.samplesDirectory)
        for name in targetFiles.keys.sorted() {
            guard AppBackupSpec.isAllowedShotSampleFileName(name) else {
                throw AppBackupError.disallowedPath("\(AppBackupSpec.shotSamplesPrefix)\(name)")
            }
            let url = sandbox.samplesDirectory.appendingPathComponent(name)
            try BackupFS.rejectSymlinkIfPresent(at: url)
            guard restoreHooks.writeData(url, targetFiles[name]!) else {
                throw AppBackupError.ioError("failed to write sample file: \(name)")
            }
        }
        let existing = try FileManager.default.contentsOfDirectory(atPath: sandbox.samplesDirectory.path)
        for name in existing where AppBackupSpec.isAllowedShotSampleFileName(name) && targetFiles[name] == nil {
            let url = sandbox.samplesDirectory.appendingPathComponent(name)
            try BackupFS.rejectSymlinkIfPresent(at: url)
            guard restoreHooks.removeFile(url) else {
                throw AppBackupError.ioError("failed to remove stale sample file: \(name)")
            }
        }
    }

    private func readManagedWallpaperNames() throws -> [String] {
        guard BackupFS.directoryExists(at: sandbox.backgroundsDirectory) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: sandbox.backgroundsDirectory.path)
            .filter { AppBackupSpec.extractWallpaperId(fromFileName: $0) != nil }
    }

    private func readManagedWallpapers() throws -> [String: Data] {
        var result: [String: Data] = [:]
        for name in try readManagedWallpaperNames() {
            let url = sandbox.backgroundsDirectory.appendingPathComponent(name)
            if let data = try BackupFS.readRegularFileNoFollow(at: url, maxBytes: AppBackupSpec.maxEntryBytes) {
                result[name] = data
            }
        }
        return result
    }

    private func removeOtherManagedWallpapers(keeping activeFileName: String?) throws {
        for name in try readManagedWallpaperNames() where name != activeFileName {
            let url = sandbox.backgroundsDirectory.appendingPathComponent(name)
            try BackupFS.rejectSymlinkIfPresent(at: url)
            guard restoreHooks.removeFile(url) else {
                throw AppBackupError.ioError("failed to remove stale wallpaper: \(name)")
            }
        }
    }

    // MARK: - Summary (Read-Only)

    private func summarize(_ snapshot: ExportSnapshot) async -> AppBackupSummary {
        var customCurves = 0
        var curveSequences = 0
        var beans = 0
        var shotIds = Set<String>()

        if let tempDir = try? BackupFS.makeTemporaryPrivateDirectory(prefix: "openhoyi-backup-summary") {
            defer { try? FileManager.default.removeItem(at: tempDir) }
            if let bytes = snapshot.coreFiles[CustomCurveStore.fileName] {
                let url = tempDir.appendingPathComponent(CustomCurveStore.fileName)
                if DurableFileStore.writeAtomicDurable(data: bytes, to: url),
                   let store = try? CustomCurveStore(fileURL: url) {
                    customCurves = await store.list().count
                }
            }
            if let bytes = snapshot.coreFiles[CurveSequenceStore.fileName] {
                let url = tempDir.appendingPathComponent(CurveSequenceStore.fileName)
                if DurableFileStore.writeAtomicDurable(data: bytes, to: url),
                   let store = try? CurveSequenceStore(fileURL: url) {
                    curveSequences = await store.list().count
                }
            }
            if let bytes = snapshot.coreFiles[BeanInventoryStore.fileName] {
                let url = tempDir.appendingPathComponent(BeanInventoryStore.fileName)
                if DurableFileStore.writeAtomicDurable(data: bytes, to: url),
                   let store = try? BeanInventoryStore(fileURL: url) {
                    beans = await store.batches().count
                }
            }
            if let bytes = snapshot.coreFiles[BrewJournalStore.fileName] {
                let url = tempDir.appendingPathComponent(BrewJournalStore.fileName)
                if DurableFileStore.writeAtomicDurable(data: bytes, to: url),
                   let store = try? BrewJournalStore(
                    fileURL: url,
                    timingEvidence: { [:] },
                    writer: { _, _ in true }
                   ) {
                    for entry in await store.entries() {
                        shotIds.insert(entry.observation.id)
                    }
                }
            }
        }

        if case .string(let rawHistory)? = snapshot.preferences[PreferenceGroup.shotHistory.rawValue]?[ShotHistoryStore.entriesBackupKey] {
            shotIds.formUnion(Self.parseShotHistoryIds(from: rawHistory))
        }

        let shotSamples = snapshot.shotSamples.keys.filter { $0.hasPrefix("samples-") }.count
        let preferenceGroups = AppBackupSpec.appPreferences.filter { name in
            snapshot.preferences[name]?.isEmpty == false
        }.count

        return AppBackupSummary(
            customCurves: customCurves,
            curveSequences: curveSequences,
            beans: beans,
            shots: shotIds.count,
            shotSamples: shotSamples,
            hasCustomWallpaper: snapshot.activeWallpaperId != nil && snapshot.activeWallpaperBytes != nil,
            preferenceGroups: preferenceGroups
        )
    }

    private static func parseShotHistoryIds(from tsv: String) -> Set<String> {
        var ids = Set<String>()
        var lines = tsv.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        if lines.last == "" { lines.removeLast() }
        for line in lines {
            if line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard (8...14).contains(fields.count),
                  let id = base64UrlDecode(String(fields[0])), !id.isEmpty,
                  let startedAtMs = Int64(fields[2]), startedAtMs >= 0,
                  ShotStatus(rawValue: String(fields[5])) != nil else {
                continue
            }
            ids.insert(id)
        }
        return ids
    }

    private static func base64UrlDecode(_ text: String) -> String? {
        var base64 = text
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// MARK: - Filesystem Helpers

private enum BackupFS {
    static func directoryExists(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFDIR
    }

    static func isRegularFileNoFollow(at url: URL) -> Bool {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return false }
        return (st.st_mode & S_IFMT) == S_IFREG
    }

    static func rejectSymlinkIfPresent(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AppBackupError.symlinkDetected(url.path)
            }
        }
    }

    static func ensurePrivateDirectory(at url: URL) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw AppBackupError.symlinkDetected(url.path)
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw AppBackupError.ioError("path is not a directory: \(url.path)")
            }
            return
        }
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(url.path, S_IRWXU)
    }

    static func makeTemporaryPrivateDirectory(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(dir.path, S_IRWXU)
        return dir
    }

    static func readRegularFileNoFollow(at url: URL, maxBytes: Int64) throws -> Data? {
        try rejectSymlinkIfPresent(at: url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw AppBackupError.symlinkDetected(url.path) }
            throw AppBackupError.ioError("open failed for \(url.lastPathComponent): \(errno)")
        }
        defer { _ = close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw AppBackupError.ioError("fstat failed for \(url.lastPathComponent): \(errno)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw AppBackupError.symlinkDetected(url.path)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw AppBackupError.ioError("not a regular file: \(url.lastPathComponent)")
        }
        if Int64(st.st_size) > maxBytes {
            throw AppBackupError.entryTooLarge(path: url.lastPathComponent)
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = buffer.withUnsafeMutableBytes { raw -> Int in
                read(fd, raw.baseAddress, raw.count)
            }
            if count > 0 {
                guard Int64(data.count) + Int64(count) <= maxBytes else {
                    throw AppBackupError.entryTooLarge(path: url.lastPathComponent)
                }
                data.append(contentsOf: buffer[0..<count])
            } else if count == 0 {
                return data
            } else if errno == EINTR {
                continue
            } else {
                throw AppBackupError.ioError("read failed for \(url.lastPathComponent): \(errno)")
            }
        }
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let count = write(fd, base.advanced(by: written), raw.count - written)
                if count > 0 {
                    written += count
                } else if count == -1 && errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    static func preadExact(fd: Int32, count: Int, at offset: UInt64) throws -> Data {
        guard count >= 0 else {
            throw AppBackupError.invalidArchive("negative read length")
        }
        if count == 0 { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        var total = 0
        while total < count {
            let readCount = bytes.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return pread(fd, base.advanced(by: total), count - total, off_t(offset) + off_t(total))
            }
            if readCount > 0 {
                total += readCount
            } else if readCount == 0 {
                throw AppBackupError.invalidArchive("unexpected EOF reading archive")
            } else if errno == EINTR {
                continue
            } else {
                throw AppBackupError.ioError("pread failed: \(errno)")
            }
        }
        return Data(bytes)
    }
}

// MARK: - Self-Contained Streaming PKZIP 2.0 Codec (`zlib`)

private enum ZipArchiveCodec {
    private static let localHeaderSig: UInt32 = 0x04034B50
    private static let centralHeaderSig: UInt32 = 0x02014B50
    private static let eocdSig: UInt32 = 0x06054B50
    private static let utf8Flag: UInt16 = 0x0800
    private static let dataDescriptorFlag: UInt16 = 0x0008
    private static let encryptedFlagsMask: UInt16 = 0x0041
    private static let methodStored: UInt16 = 0
    private static let methodDeflated: UInt16 = 8
    private static let unixSymlinkMode: UInt32 = 0o120000
    private static let unixTypeMask: UInt32 = 0o170000
    private static let unixRegularFileAttrs: UInt32 = UInt32(0o100644) << 16
    private static let centralHeaderFixedSize: UInt64 = 46
    private static let maxCentralDirectoryBytes: UInt64 = 16 * 1024 * 1024
    private static let maxEntryNameBytes = 1_024

    struct EntryInfo {
        let name: String
        let nameBytes: Data
        let flags: UInt16
        let method: UInt16
        let crc32: UInt32
        let compressedSize: UInt64
        let uncompressedSize: UInt64
        let externalAttrs: UInt32
        let localHeaderOffset: UInt64
        let dataOffset: UInt64
    }

    struct ExtractedEntry {
        let data: Data
        let uncompressedBytes: Int64
        let sha256Hex: String
    }

    final class Reader {
        private var fd: Int32
        let manifestEntry: EntryInfo?
        let payloadEntries: [EntryInfo]

        init(fd: Int32, manifestEntry: EntryInfo?, payloadEntries: [EntryInfo]) {
            self.fd = fd
            self.manifestEntry = manifestEntry
            self.payloadEntries = payloadEntries
        }

        deinit {
            close()
        }

        func close() {
            if fd >= 0 {
                _ = DarwinClose.closeDescriptor(fd)
                fd = -1
            }
        }

        func extractEntry(_ entry: EntryInfo, currentTotalBytes: Int64) throws -> ExtractedEntry {
            guard fd >= 0 else {
                throw AppBackupError.ioError("archive reader closed")
            }
            if entry.uncompressedSize > UInt64(AppBackupSpec.maxEntryBytes) {
                throw AppBackupError.entryTooLarge(path: entry.name)
            }
            var hasher = SHA256()
            var output = Data()
            if entry.uncompressedSize <= UInt64(AppBackupSpec.maxEntryBytes) {
                output.reserveCapacity(Int(min(entry.uncompressedSize, 1_048_576)))
            }

            var runningCRC: UInt = 0
            var uncompressedTotal: Int64 = 0
            var compressedOffset: UInt64 = 0
            let chunkLimit = 65_536

            func appendChunk(_ slice: UnsafeRawBufferPointer) throws {
                let count = Int64(slice.count)
                guard count > 0 else { return }
                guard count <= AppBackupSpec.maxEntryBytes - uncompressedTotal else {
                    throw AppBackupError.entryTooLarge(path: entry.name)
                }
                guard currentTotalBytes + uncompressedTotal <= AppBackupSpec.maxArchiveUncompressedBytes - count else {
                    throw AppBackupError.archiveTooLarge
                }
                uncompressedTotal += count
                guard UInt64(uncompressedTotal) <= entry.uncompressedSize else {
                    throw AppBackupError.sizeMismatch(path: entry.name)
                }
                #if canImport(zlib)
                if let base = slice.baseAddress?.assumingMemoryBound(to: Bytef.self) {
                    runningCRC = zlib.crc32(runningCRC, base, uInt(slice.count))
                }
                #endif
                hasher.update(bufferPointer: slice)
                output.append(contentsOf: slice.bindMemory(to: UInt8.self))
            }

            switch entry.method {
            case methodStored:
                guard entry.compressedSize == entry.uncompressedSize else {
                    throw AppBackupError.sizeMismatch(path: entry.name)
                }
                while compressedOffset < entry.compressedSize {
                    let toRead = Int(min(UInt64(chunkLimit), entry.compressedSize - compressedOffset))
                    let chunk = try BackupFS.preadExact(fd: fd, count: toRead, at: entry.dataOffset + compressedOffset)
                    compressedOffset += UInt64(chunk.count)
                    try chunk.withUnsafeBytes { raw in
                        try appendChunk(raw)
                    }
                }

            case methodDeflated:
                #if canImport(zlib)
                var zstream = z_stream()
                let initCode = inflateInit2_(
                    &zstream,
                    -MAX_WBITS,
                    ZLIB_VERSION,
                    Int32(MemoryLayout<z_stream>.size)
                )
                guard initCode == Z_OK else {
                    throw AppBackupError.invalidArchive("zlib inflate init failed for \(entry.name)")
                }
                defer { _ = inflateEnd(&zstream) }

                var outBuffer = [UInt8](repeating: 0, count: chunkLimit)
                var reachedEnd = false

                while !reachedEnd {
                    if zstream.avail_in == 0 && compressedOffset < entry.compressedSize {
                        let toRead = Int(min(UInt64(chunkLimit), entry.compressedSize - compressedOffset))
                        let inChunk = try BackupFS.preadExact(fd: fd, count: toRead, at: entry.dataOffset + compressedOffset)
                        compressedOffset += UInt64(inChunk.count)
                        try inChunk.withUnsafeBytes { rawIn in
                            guard let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self) else { return }
                            zstream.next_in = UnsafeMutablePointer(mutating: base)
                            zstream.avail_in = uInt(rawIn.count)
                            while zstream.avail_in > 0 && !reachedEnd {
                                let (code, produced) = outBuffer.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                                    zstream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                                    zstream.avail_out = uInt(rawOut.count)
                                    let status = inflate(&zstream, Z_NO_FLUSH)
                                    return (status, rawOut.count - Int(zstream.avail_out))
                                }
                                if produced > 0 {
                                    try outBuffer.withUnsafeBytes { rawOut in
                                        let slice = UnsafeRawBufferPointer(rebasing: rawOut[0..<produced])
                                        try appendChunk(slice)
                                    }
                                }
                                if code == Z_STREAM_END {
                                    reachedEnd = true
                                } else if code != Z_OK {
                                    throw AppBackupError.invalidArchive("corrupted deflate stream for \(entry.name)")
                                }
                            }
                        }
                    } else {
                        let (code, produced) = outBuffer.withUnsafeMutableBytes { rawOut -> (Int32, Int) in
                            zstream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                            zstream.avail_out = uInt(rawOut.count)
                            let status = inflate(&zstream, Z_SYNC_FLUSH)
                            return (status, rawOut.count - Int(zstream.avail_out))
                        }
                        if produced > 0 {
                            try outBuffer.withUnsafeBytes { rawOut in
                                let slice = UnsafeRawBufferPointer(rebasing: rawOut[0..<produced])
                                try appendChunk(slice)
                            }
                        }
                        if code == Z_STREAM_END {
                            reachedEnd = true
                        } else if code != Z_OK {
                            throw AppBackupError.invalidArchive("truncated deflate stream for \(entry.name)")
                        } else if produced == 0 && zstream.avail_in == 0 && compressedOffset >= entry.compressedSize {
                            throw AppBackupError.invalidArchive("incomplete deflate stream for \(entry.name)")
                        }
                    }
                }
                if zstream.avail_in != 0 || compressedOffset != entry.compressedSize {
                    throw AppBackupError.invalidArchive("unexpected trailing compressed bytes for \(entry.name)")
                }
                #else
                throw AppBackupError.invalidArchive("zlib unavailable")
                #endif

            default:
                throw AppBackupError.invalidArchive("unsupported compression method for \(entry.name)")
            }

            guard UInt64(uncompressedTotal) == entry.uncompressedSize else {
                throw AppBackupError.sizeMismatch(path: entry.name)
            }
            #if canImport(zlib)
            let computedCRC = UInt32(truncatingIfNeeded: runningCRC)
            guard computedCRC == entry.crc32 else {
                throw AppBackupError.invalidArchive("CRC-32 mismatch for \(entry.name)")
            }
            #endif
            let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return ExtractedEntry(data: output, uncompressedBytes: uncompressedTotal, sha256Hex: digestHex)
        }
    }

    static func write(
        to destinationURL: URL,
        createdAtMs: Int64,
        manifestData: Data,
        sortedPaths: [String],
        payloads: [String: Data]
    ) throws {
        let target = destinationURL.standardizedFileURL
        try BackupFS.rejectSymlinkIfPresent(at: target)
        let parent = target.deletingLastPathComponent()
        try BackupFS.ensurePrivateDirectory(at: parent)

        let tempURL = parent.appendingPathComponent(".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard fd >= 0 else {
            throw AppBackupError.ioError("failed to create temp zip: \(errno)")
        }

        var committed = false
        defer {
            if !committed {
                _ = DarwinClose.closeDescriptor(fd)
                _ = unlink(tempURL.path)
            }
        }

        let (dosTime, dosDate) = dosTimestamp(fromEpochMs: createdAtMs)
        var currentOffset: UInt64 = 0
        struct CDRecord {
            let nameBytes: Data
            let method: UInt16
            let crc: UInt32
            let compressedSize: UInt32
            let uncompressedSize: UInt32
            let localOffset: UInt32
        }
        var records: [CDRecord] = []
        records.reserveCapacity(sortedPaths.count + 1)

        func writeBytes(_ data: Data) throws {
            guard !data.isEmpty else { return }
            guard currentOffset + UInt64(data.count) <= UInt64(UInt32.max) else {
                throw AppBackupError.archiveTooLarge
            }
            guard BackupFS.writeAll(fd: fd, data: data) else {
                throw AppBackupError.ioError("write temp zip failed: \(errno)")
            }
            currentOffset += UInt64(data.count)
        }

        func writeEntry(name: String, data: Data) throws {
            guard currentOffset <= UInt64(UInt32.max) else {
                throw AppBackupError.archiveTooLarge
            }
            let nameBytes = Data(name.utf8)
            guard nameBytes.count <= Int(UInt16.max) else {
                throw AppBackupError.disallowedPath(name)
            }
            let localOffset = UInt32(currentOffset)

            #if canImport(zlib)
            let method = methodDeflated
            let checksum = computeCRC32(data)
            let compressedData = try rawDeflate(data)
            #else
            let method = methodStored
            let checksum: UInt32 = 0
            let compressedData = data
            #endif

            guard compressedData.count <= Int(UInt32.max),
                  data.count <= Int(UInt32.max) else {
                throw AppBackupError.archiveTooLarge
            }

            var header = Data()
            header.reserveCapacity(30 + nameBytes.count)
            appendU32(localHeaderSig, to: &header)
            appendU16(20, to: &header)
            appendU16(utf8Flag, to: &header)
            appendU16(method, to: &header)
            appendU16(dosTime, to: &header)
            appendU16(dosDate, to: &header)
            appendU32(checksum, to: &header)
            appendU32(UInt32(compressedData.count), to: &header)
            appendU32(UInt32(data.count), to: &header)
            appendU16(UInt16(nameBytes.count), to: &header)
            appendU16(0, to: &header)
            header.append(nameBytes)

            try writeBytes(header)
            try writeBytes(compressedData)

            records.append(CDRecord(
                nameBytes: nameBytes,
                method: method,
                crc: checksum,
                compressedSize: UInt32(compressedData.count),
                uncompressedSize: UInt32(data.count),
                localOffset: localOffset
            ))
        }

        // manifest.json MUST be the first entry in exported ZIPs.
        try writeEntry(name: AppBackupSpec.manifestPath, data: manifestData)
        for path in sortedPaths {
            try writeEntry(name: path, data: payloads[path]!)
        }

        let cdOffset = currentOffset

        for record in records {
            var cd = Data()
            cd.reserveCapacity(46 + record.nameBytes.count)
            appendU32(centralHeaderSig, to: &cd)
            appendU16(0x0314, to: &cd) // Unix, ZIP 2.0
            appendU16(20, to: &cd)
            appendU16(utf8Flag, to: &cd)
            appendU16(record.method, to: &cd)
            appendU16(dosTime, to: &cd)
            appendU16(dosDate, to: &cd)
            appendU32(record.crc, to: &cd)
            appendU32(record.compressedSize, to: &cd)
            appendU32(record.uncompressedSize, to: &cd)
            appendU16(UInt16(record.nameBytes.count), to: &cd)
            appendU16(0, to: &cd)
            appendU16(0, to: &cd)
            appendU16(0, to: &cd)
            appendU16(0, to: &cd)
            appendU32(unixRegularFileAttrs, to: &cd)
            appendU32(record.localOffset, to: &cd)
            cd.append(record.nameBytes)
            try writeBytes(cd)
        }

        let cdSize = currentOffset - cdOffset
        guard cdSize <= UInt64(UInt32.max), records.count <= Int(UInt16.max) else {
            throw AppBackupError.archiveTooLarge
        }
        var eocd = Data()
        eocd.reserveCapacity(22)
        appendU32(eocdSig, to: &eocd)
        appendU16(0, to: &eocd)
        appendU16(0, to: &eocd)
        appendU16(UInt16(records.count), to: &eocd)
        appendU16(UInt16(records.count), to: &eocd)
        appendU32(UInt32(cdSize), to: &eocd)
        appendU32(UInt32(cdOffset), to: &eocd)
        appendU16(0, to: &eocd)
        try writeBytes(eocd)

        let synced = DurableFileStore.syncDescriptor(fd)
        let closed = DarwinClose.closeDescriptor(fd)
        committed = true
        guard synced && closed else {
            _ = unlink(tempURL.path)
            throw AppBackupError.ioError("sync/close temp zip failed")
        }
        guard rename(tempURL.path, target.path) == 0 else {
            let err = errno
            _ = unlink(tempURL.path)
            throw AppBackupError.ioError("rename temp zip failed: \(err)")
        }
        _ = DurableFileStore.syncDirectory(at: parent)
    }

    static func openAndValidate(url: URL) throws -> Reader {
        try BackupFS.rejectSymlinkIfPresent(at: url)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw AppBackupError.symlinkDetected(url.path) }
            throw AppBackupError.ioError("open archive failed: \(errno)")
        }
        var shouldClose = true
        defer {
            if shouldClose {
                _ = DarwinClose.closeDescriptor(fd)
            }
        }

        var st = stat()
        guard fstat(fd, &st) == 0 else {
            throw AppBackupError.ioError("fstat archive failed: \(errno)")
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw AppBackupError.symlinkDetected(url.path)
        }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw AppBackupError.invalidArchive("archive path is not a regular file")
        }
        let fileSize = UInt64(max(0, st.st_size))
        guard fileSize >= 22 else {
            throw AppBackupError.invalidArchive("archive is too small")
        }

        // Locate End of Central Directory record (at most 22 + 65,535 bytes from EOF).
        let searchWindow = Int(min(fileSize, 65_557))
        let searchStart = fileSize - UInt64(searchWindow)
        let tail = try BackupFS.preadExact(fd: fd, count: searchWindow, at: searchStart)
        var eocdOffsetInTail: Int?
        var cursor = searchWindow - 22
        while cursor >= 0 {
            if readU32(tail, at: cursor) == eocdSig {
                let commentLen = Int(readU16(tail, at: cursor + 20))
                if cursor + 22 + commentLen == searchWindow {
                    eocdOffsetInTail = cursor
                    break
                }
            }
            if cursor == 0 { break }
            cursor -= 1
        }
        guard let eocdLocal = eocdOffsetInTail else {
            throw AppBackupError.invalidArchive("missing end of central directory")
        }
        let eocdPos = searchStart + UInt64(eocdLocal)
        let diskNumber = readU16(tail, at: eocdLocal + 4)
        let cdStartDisk = readU16(tail, at: eocdLocal + 6)
        let entriesOnDisk = readU16(tail, at: eocdLocal + 8)
        let totalEntries = readU16(tail, at: eocdLocal + 10)
        let cdSize32 = readU32(tail, at: eocdLocal + 12)
        let cdOffset32 = readU32(tail, at: eocdLocal + 16)

        guard diskNumber == 0, cdStartDisk == 0, entriesOnDisk == totalEntries else {
            throw AppBackupError.invalidArchive("multi-disk ZIP archives are not supported")
        }
        guard totalEntries != UInt16.max, cdSize32 != UInt32.max, cdOffset32 != UInt32.max else {
            throw AppBackupError.invalidArchive("ZIP64 archives are not supported")
        }
        guard Int(totalEntries) <= AppBackupSpec.maxEntryCount else {
            throw AppBackupError.tooManyEntries
        }
        let cdSize = UInt64(cdSize32)
        let cdOffset = UInt64(cdOffset32)
        guard cdOffset <= eocdPos, cdSize <= eocdPos - cdOffset else {
            throw AppBackupError.invalidArchive("central directory bounds exceed archive size")
        }
        guard cdSize <= maxCentralDirectoryBytes else {
            throw AppBackupError.invalidArchive("central directory exceeds size limit")
        }

        // Stream central directory entries one header at a time to avoid allocating `cdSize`.
        let cdEnd = cdOffset + cdSize
        var cdCursor = cdOffset
        var seenNames = Set<String>()
        var manifestEntry: EntryInfo?
        var payloadEntries: [EntryInfo] = []
        var nonDirCount = 0

        for _ in 0..<Int(totalEntries) {
            guard centralHeaderFixedSize <= cdEnd - cdCursor else {
                throw AppBackupError.invalidArchive("truncated central directory entry")
            }
            let header = try BackupFS.preadExact(fd: fd, count: Int(centralHeaderFixedSize), at: cdCursor)
            guard readU32(header, at: 0) == centralHeaderSig else {
                throw AppBackupError.invalidArchive("invalid central directory signature")
            }
            let flags = readU16(header, at: 8)
            let method = readU16(header, at: 10)
            let crc = readU32(header, at: 16)
            let compSize32 = readU32(header, at: 20)
            let uncompSize32 = readU32(header, at: 24)
            let nameLen = Int(readU16(header, at: 28))
            let extraLen = Int(readU16(header, at: 30))
            let commentLen = Int(readU16(header, at: 32))
            let externalAttrs = readU32(header, at: 38)
            let localOffset32 = readU32(header, at: 42)
            guard nameLen > 0, nameLen <= maxEntryNameBytes else {
                throw AppBackupError.invalidArchive("invalid central directory filename length")
            }
            let variableLen = UInt64(nameLen) + UInt64(extraLen) + UInt64(commentLen)
            guard variableLen <= cdEnd - cdCursor - centralHeaderFixedSize else {
                throw AppBackupError.invalidArchive("truncated central directory variable fields")
            }
            let nameBytes = try BackupFS.preadExact(
                fd: fd,
                count: nameLen,
                at: cdCursor + centralHeaderFixedSize
            )
            cdCursor += centralHeaderFixedSize + variableLen

            guard let name = String(data: nameBytes, encoding: .utf8), !name.isEmpty else {
                throw AppBackupError.invalidArchive("invalid UTF-8 entry name")
            }

            // Reject Unix symlinks BEFORE skipping directories or inspecting names.
            if ((externalAttrs >> 16) & unixTypeMask) == unixSymlinkMode {
                throw AppBackupError.symlinkDetected(name)
            }
            if (flags & encryptedFlagsMask) != 0 {
                throw AppBackupError.invalidArchive("encrypted ZIP entries are not supported: \(name)")
            }
            guard compSize32 != UInt32.max, uncompSize32 != UInt32.max, localOffset32 != UInt32.max else {
                throw AppBackupError.invalidArchive("ZIP64 entry is not supported: \(name)")
            }
            guard method == methodStored || method == methodDeflated else {
                throw AppBackupError.invalidArchive("unsupported compression method for \(name)")
            }

            if name.hasSuffix("/") {
                guard !name.hasPrefix("/"), !name.contains("\\"), !name.contains("..") else {
                    throw AppBackupError.disallowedPath(name)
                }
                continue
            }

            nonDirCount += 1
            guard nonDirCount <= AppBackupSpec.maxEntryCount else {
                throw AppBackupError.tooManyEntries
            }

            if name == AppBackupSpec.manifestPath {
                if manifestEntry != nil {
                    throw AppBackupError.duplicateEntry(name)
                }
            } else {
                guard !name.hasPrefix("/"),
                      !name.contains("\\"),
                      !name.contains(".."),
                      !name.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
                    throw AppBackupError.disallowedPath(name)
                }
                guard seenNames.insert(name).inserted else {
                    throw AppBackupError.duplicateEntry(name)
                }
            }

            // Cross-check local file header at `localOffset`.
            let localOffset = UInt64(localOffset32)
            guard localOffset + 30 <= cdOffset else {
                throw AppBackupError.invalidArchive("local header offset out of range: \(name)")
            }
            let localHeader = try BackupFS.preadExact(fd: fd, count: 30, at: localOffset)
            guard readU32(localHeader, at: 0) == localHeaderSig else {
                throw AppBackupError.invalidArchive("invalid local file header signature: \(name)")
            }
            let localFlags = readU16(localHeader, at: 6)
            let localMethod = readU16(localHeader, at: 8)
            let localCRC = readU32(localHeader, at: 14)
            let localCompSize = readU32(localHeader, at: 18)
            let localUncompSize = readU32(localHeader, at: 22)
            let localNameLen = Int(readU16(localHeader, at: 26))
            let localExtraLen = Int(readU16(localHeader, at: 28))
            guard (localFlags & encryptedFlagsMask) == 0, localMethod == method else {
                throw AppBackupError.invalidArchive("local header mismatch for \(name)")
            }
            if (localFlags & dataDescriptorFlag) == 0 {
                guard localCRC == crc, localCompSize == compSize32, localUncompSize == uncompSize32 else {
                    throw AppBackupError.invalidArchive("local header metadata mismatch for \(name)")
                }
            }
            let localNameData = try BackupFS.preadExact(fd: fd, count: localNameLen, at: localOffset + 30)
            guard localNameData == nameBytes else {
                throw AppBackupError.invalidArchive("local header filename mismatch for \(name)")
            }
            let dataOffset = localOffset + 30 + UInt64(localNameLen) + UInt64(localExtraLen)
            let compSize = UInt64(compSize32)
            guard dataOffset <= cdOffset, compSize <= cdOffset - dataOffset else {
                throw AppBackupError.invalidArchive("entry payload out of range for \(name)")
            }

            let info = EntryInfo(
                name: name,
                nameBytes: nameBytes,
                flags: flags,
                method: method,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: UInt64(uncompSize32),
                externalAttrs: externalAttrs,
                localHeaderOffset: localOffset,
                dataOffset: dataOffset
            )
            if name == AppBackupSpec.manifestPath {
                manifestEntry = info
            } else {
                payloadEntries.append(info)
            }
        }
        guard cdCursor == cdEnd else {
            throw AppBackupError.invalidArchive("trailing garbage in central directory")
        }

        // Prevent overlapping local file entries.
        let allEntries = ([manifestEntry].compactMap { $0 } + payloadEntries)
            .sorted { $0.localHeaderOffset < $1.localHeaderOffset }
        var previousEnd: UInt64 = 0
        for entry in allEntries {
            guard entry.localHeaderOffset >= previousEnd else {
                throw AppBackupError.invalidArchive("overlapping ZIP entries detected")
            }
            previousEnd = entry.dataOffset + entry.compressedSize
        }

        shouldClose = false
        return Reader(fd: fd, manifestEntry: manifestEntry, payloadEntries: payloadEntries)
    }

    #if canImport(zlib)
    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: Bytef.self) else {
                return UInt32(truncatingIfNeeded: crc32(0, nil, 0))
            }
            return UInt32(truncatingIfNeeded: crc32(0, base, uInt(raw.count)))
        }
    }

    private static func rawDeflate(_ data: Data) throws -> Data {
        var zstream = z_stream()
        let initCode = deflateInit2_(
            &zstream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initCode == Z_OK else {
            throw AppBackupError.ioError("deflate init failed: \(initCode)")
        }
        defer { _ = deflateEnd(&zstream) }

        var output = Data()
        var outBuffer = [UInt8](repeating: 0, count: 65_536)
        try data.withUnsafeBytes { rawIn in
            if let base = rawIn.baseAddress?.assumingMemoryBound(to: Bytef.self), !rawIn.isEmpty {
                zstream.next_in = UnsafeMutablePointer(mutating: base)
                zstream.avail_in = uInt(rawIn.count)
            } else {
                zstream.next_in = nil
                zstream.avail_in = 0
            }
            var status: Int32 = Z_OK
            while status != Z_STREAM_END {
                let produced = outBuffer.withUnsafeMutableBytes { rawOut -> Int in
                    zstream.next_out = rawOut.baseAddress?.assumingMemoryBound(to: Bytef.self)
                    zstream.avail_out = uInt(rawOut.count)
                    status = deflate(&zstream, Z_FINISH)
                    return rawOut.count - Int(zstream.avail_out)
                }
                if produced > 0 {
                    output.append(contentsOf: outBuffer[0..<produced])
                }
                if status != Z_OK && status != Z_STREAM_END {
                    throw AppBackupError.ioError("deflate failed: \(status)")
                }
            }
        }
        return output
    }
    #endif

    private static func dosTimestamp(fromEpochMs epochMs: Int64) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let clampedMs = max(epochMs, 315_532_800_000) // 1980-01-01T00:00:00Z
        let comps = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: Date(timeIntervalSince1970: Double(clampedMs) / 1_000.0)
        )
        let year = min(max(comps.year ?? 1980, 1980), 2107)
        let month = min(max(comps.month ?? 1, 1), 12)
        let day = min(max(comps.day ?? 1, 1), 31)
        let hour = min(max(comps.hour ?? 0, 0), 23)
        let minute = min(max(comps.minute ?? 0, 0), 59)
        let second = min(max((comps.second ?? 0) / 2, 0), 29)
        let dosTime = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }

    private static func appendU16(_ value: UInt16, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendU32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func readU16(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    private static func readU32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }
}

private enum DarwinClose {
    static func closeDescriptor(_ fd: Int32) -> Bool {
        while true {
            if close(fd) == 0 {
                return true
            }
            if errno == EINTR {
                continue
            }
            return false
        }
    }
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
