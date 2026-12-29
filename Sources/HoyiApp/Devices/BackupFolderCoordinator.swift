import Foundation
import HoyiData
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(Darwin)
import Darwin
#endif

enum BackupFolderError: Error, Equatable, Sendable {
    case symlinkDetected
    case notADirectory
    case accessDenied
    case notWritable
    case bookmarkCreationFailed
}

enum AutoBackupRunResult: Equatable, Sendable {
    case skippedNotDue
    case skippedBusy
    case skippedDeviceActive
    case skippedNoFolder
    case permissionLost(String)
    case succeeded(fileName: String, prunedCount: Int, manifest: AppBackupManifest)
    case failed(String)
}

/// System folder picker sheet wrapping `UIDocumentPickerViewController` with `.folder` and `asCopy: false`.
struct BackupFolderPickerSheet: UIViewControllerRepresentable {
    let onPick: (URL) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick, onCancel: onCancel)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private let onPick: (URL) -> Void
        private let onCancel: () -> Void

        init(onPick: @escaping (URL) -> Void, onCancel: @escaping () -> Void) {
            self.onPick = onPick
            self.onCancel = onCancel
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else {
                onCancel()
                return
            }
            onPick(url)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onCancel()
        }
    }
}

/// Off-main-actor filesystem, bookmark, `NSFileCoordinator`, and streaming copy helpers.
private enum BackupFolderIO {
    enum ProbeOutcome: Sendable {
        case accessible(label: String?, refreshedBookmark: Data?)
        case permissionLost(String)
        case transientFailure(String)
    }

    enum WriteOutcome: Sendable {
        case succeeded(prunedCount: Int, pruneWarning: String?, refreshedBookmark: Data?)
        case permissionLost(String)
        case failed(String)
    }

    static func resolveAndProbe(bookmarkData: Data) -> ProbeOutcome {
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try resolveBookmark(bookmarkData)
        } catch {
            return .permissionLost(String(describing: error))
        }

        let accessing = resolved.url.startAccessingSecurityScopedResource()
        defer {
            if accessing { resolved.url.stopAccessingSecurityScopedResource() }
        }

        do {
            try probeFolderReadWrite(at: resolved.url)
            var refreshedBookmark: Data?
            if resolved.isStale {
                refreshedBookmark = try? resolved.url.bookmarkData(
                    options: .minimalBookmark,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            }
            let label = resolved.url.lastPathComponent.isEmpty ? nil : resolved.url.lastPathComponent
            return .accessible(label: label, refreshedBookmark: refreshedBookmark)
        } catch {
            let message = String(describing: error)
            return isPermissionError(error) ? .permissionLost(message) : .transientFailure(message)
        }
    }

    static func copyAndRotateBackup(
        tempZipURL: URL,
        fileName: String,
        bookmarkData: Data,
        engine: AppBackupEngine,
        retention: Int
    ) -> WriteOutcome {
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try resolveBookmark(bookmarkData)
        } catch {
            return .permissionLost(String(describing: error))
        }

        let accessing = resolved.url.startAccessingSecurityScopedResource()
        defer {
            if accessing { resolved.url.stopAccessingSecurityScopedResource() }
        }

        var refreshedBookmark: Data?
        if resolved.isStale {
            refreshedBookmark = try? resolved.url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        }

        do {
            try probeFolderReadWrite(at: resolved.url)
            let destinationURL = resolved.url.appendingPathComponent(fileName)
            try coordinatedAtomicCopy(from: tempZipURL, to: destinationURL)
        } catch {
            let message = String(describing: error)
            return isPermissionError(error) ? .permissionLost(message) : .failed(message)
        }

        // Archive is already durably written; isolate pruning errors as non-fatal warnings.
        do {
            let pruned = try engine.pruneAutoBackups(in: resolved.url, retention: retention)
            return .succeeded(
                prunedCount: pruned.count,
                pruneWarning: nil,
                refreshedBookmark: refreshedBookmark
            )
        } catch {
            return .succeeded(
                prunedCount: 0,
                pruneWarning: String(describing: error),
                refreshedBookmark: refreshedBookmark
            )
        }
    }

    static func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }

    static func probeFolderReadWrite(at folderURL: URL) throws {
        var st = stat()
        if lstat(folderURL.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw BackupFolderError.symlinkDetected
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw BackupFolderError.notADirectory
            }
        } else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }

        var coordinatorError: NSError?
        var probeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: folderURL, options: .forMerging, error: &coordinatorError) { coordinatedURL in
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: coordinatedURL.path)
                let probeURL = coordinatedURL.appendingPathComponent(".openhoyi-probe-\(UUID().uuidString)")
                let fd = open(probeURL.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR)
                guard fd >= 0 else {
                    let err = errno
                    if err == EACCES || err == EPERM || err == EROFS || err == ENOENT || err == ENOTDIR || err == ELOOP {
                        throw BackupFolderError.notWritable
                    }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(err))
                }
                _ = close(fd)
                _ = unlink(probeURL.path)
            } catch {
                probeError = error
            }
        }
        if let coordinatorError {
            throw coordinatorError
        }
        if let probeError {
            throw probeError
        }
    }

    /// Stream-copies `sourceURL` into a sibling staging file and atomically replaces `destinationURL`
    /// without mapping the full archive into memory.
    private static func coordinatedAtomicCopy(from sourceURL: URL, to destinationURL: URL) throws {
        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destinationURL, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            let fm = FileManager.default
            var st = stat()
            if lstat(coordinatedURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                writeError = BackupFolderError.symlinkDetected
                return
            }

            let parentURL = coordinatedURL.deletingLastPathComponent()
            let stagingURL = parentURL.appendingPathComponent(".\(coordinatedURL.lastPathComponent).\(UUID().uuidString).tmp")
            var stagingCreated = false
            defer {
                if stagingCreated {
                    try? fm.removeItem(at: stagingURL)
                }
            }

            do {
                try fm.copyItem(at: sourceURL, to: stagingURL)
                stagingCreated = true
                if fm.fileExists(atPath: coordinatedURL.path) {
                    _ = try fm.replaceItemAt(
                        coordinatedURL,
                        withItemAt: stagingURL,
                        backupItemName: nil,
                        options: []
                    )
                    stagingCreated = false
                } else {
                    try fm.moveItem(at: stagingURL, to: coordinatedURL)
                    stagingCreated = false
                }
            } catch {
                writeError = error
            }
        }
        if let coordinatorError {
            throw coordinatorError
        }
        if let writeError {
            throw writeError
        }
    }

    /// Distinguishes permanent permission/folder/bookmark failures from transient coordinator or I/O errors.
    static func isPermissionError(_ error: Error) -> Bool {
        if error is BackupFolderError {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case NSFileNoSuchFileError,
                 NSFileReadNoSuchFileError,
                 NSFileReadNoPermissionError,
                 NSFileReadInvalidFileNameError,
                 NSFileWriteNoPermissionError,
                 NSFileWriteInvalidFileNameError,
                 NSFileWriteVolumeReadOnlyError:
                return true
            default:
                break
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EPERM, EACCES, ENOENT, ENOTDIR, EROFS, ELOOP:
                return true
            default:
                break
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isPermissionError(underlying)
        }
        return false
    }
}

/// Manages Security-Scoped Bookmark persistence and auto-backup scheduling strictly outside
/// `StorageSandbox` (in per-mode `UserDefaults`) so bookmarks and backup metadata never enter ZIPs.
@MainActor
@Observable
final class BackupFolderCoordinator {
    let mode: AppRuntimeMode
    private let userDefaults: UserDefaults
    private let bookmarkKey: String
    private let scheduleKey: String

    private(set) var scheduleState: AutoBackupScheduleState
    private(set) var isRunningBackup: Bool = false
    private(set) var lastRunResult: AutoBackupRunResult?
    private(set) var lastPruneWarning: String?

    var folderDisplayName: String? {
        scheduleState.folderLabel
    }

    var hasAuthorizedFolder: Bool {
        guard let data = userDefaults.data(forKey: bookmarkKey), !data.isEmpty else { return false }
        return scheduleState.lastAutoOutcome != .permissionLost
    }

    var isPermissionLost: Bool {
        scheduleState.lastAutoOutcome == .permissionLost
    }

    init(mode: AppRuntimeMode, userDefaults: UserDefaults = .standard) {
        self.mode = mode
        self.userDefaults = userDefaults
        self.bookmarkKey = "openhoyi.backup.folderBookmark.\(mode.rawValue)"
        self.scheduleKey = "openhoyi.backup.scheduleState.\(mode.rawValue)"

        if let data = userDefaults.data(forKey: scheduleKey),
           var decoded = try? JSONDecoder().decode(AutoBackupScheduleState.self, from: data) {
            decoded.folderBookmarkData = nil
            self.scheduleState = decoded
        } else {
            self.scheduleState = AutoBackupScheduleState()
        }
    }

    @discardableResult
    func selectFolder(url: URL) throws -> String {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }

        try BackupFolderIO.probeFolderReadWrite(at: url)

        let bookmark: Data
        do {
            bookmark = try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            throw BackupFolderError.bookmarkCreationFailed
        }

        let displayName = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        userDefaults.set(bookmark, forKey: bookmarkKey)
        scheduleState.markAuthorized(folderLabel: displayName, bookmarkData: nil)
        persistScheduleState()
        return displayName
    }

    func refreshAccessStatus(nowMs: Int64) async -> Bool {
        _ = nowMs
        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if scheduleState.folderLabel != nil || scheduleState.autoEnabled {
                markPermissionLost("Backup folder bookmark missing")
            }
            return false
        }

        let outcome = await Task.detached(priority: .utility) {
            BackupFolderIO.resolveAndProbe(bookmarkData: bookmark)
        }.value

        switch outcome {
        case .accessible(let label, let refreshedBookmark):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
            }
            let effectiveLabel = label ?? scheduleState.folderLabel
            if scheduleState.lastAutoOutcome == .permissionLost || scheduleState.folderLabel != effectiveLabel {
                scheduleState.markAuthorized(folderLabel: effectiveLabel, bookmarkData: nil)
                persistScheduleState()
            }
            return true
        case .permissionLost(let message):
            markPermissionLost(message)
            return false
        case .transientFailure(let message):
            if scheduleState.lastAutoOutcome != .permissionLost {
                scheduleState.recordAutoFailure(error: message)
                persistScheduleState()
            }
            return false
        }
    }

    func updateAutoEnabled(_ enabled: Bool) {
        scheduleState.autoEnabled = enabled
        persistScheduleState()
    }

    func updateInterval(_ interval: AppBackupInterval) {
        scheduleState.interval = interval
        persistScheduleState()
    }

    func recordManualBackupSuccess(atMs: Int64) {
        scheduleState.recordManualSuccess(atMs: atMs)
        persistScheduleState()
    }

    func clearFolder() {
        userDefaults.removeObject(forKey: bookmarkKey)
        scheduleState.folderBookmarkData = nil
        scheduleState.folderLabel = nil
        scheduleState.autoEnabled = false
        if scheduleState.lastAutoOutcome == .permissionLost {
            scheduleState.lastAutoOutcome = .none
        }
        scheduleState.lastAutoError = nil
        persistScheduleState()
        lastRunResult = nil
        lastPruneWarning = nil
    }

    func runAutoBackupIfDue(
        engine: AppBackupEngine,
        appInfo: AppBackupAppInfo,
        isDeviceOperationActive: Bool,
        nowMs: Int64
    ) async -> AutoBackupRunResult {
        guard !isRunningBackup else {
            return .skippedBusy
        }
        guard !isDeviceOperationActive else {
            let result = AutoBackupRunResult.skippedDeviceActive
            lastRunResult = result
            return result
        }
        if scheduleState.lastAutoOutcome == .permissionLost {
            let message = scheduleState.lastAutoError ?? "Backup folder permission lost"
            let result = AutoBackupRunResult.permissionLost(message)
            lastRunResult = result
            return result
        }
        guard userDefaults.data(forKey: bookmarkKey)?.isEmpty == false else {
            if scheduleState.folderLabel != nil || scheduleState.autoEnabled {
                let message = "Backup folder bookmark missing"
                markPermissionLost(message)
                let result = AutoBackupRunResult.permissionLost(message)
                lastRunResult = result
                return result
            }
            let result = AutoBackupRunResult.skippedNoFolder
            lastRunResult = result
            return result
        }
        guard scheduleState.isDue(nowMs: nowMs, hasFolderAccess: hasAuthorizedFolder) else {
            let result = AutoBackupRunResult.skippedNotDue
            lastRunResult = result
            return result
        }
        return await runAutoBackupNow(
            engine: engine,
            appInfo: appInfo,
            isDeviceOperationActive: isDeviceOperationActive,
            nowMs: nowMs
        )
    }

    func runAutoBackupNow(
        engine: AppBackupEngine,
        appInfo: AppBackupAppInfo,
        isDeviceOperationActive: Bool,
        nowMs: Int64
    ) async -> AutoBackupRunResult {
        guard !isRunningBackup else {
            return .skippedBusy
        }
        guard !isDeviceOperationActive else {
            let result = AutoBackupRunResult.skippedDeviceActive
            lastRunResult = result
            return result
        }
        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if scheduleState.folderLabel != nil || scheduleState.autoEnabled {
                let message = "Backup folder bookmark missing"
                markPermissionLost(message)
                let result = AutoBackupRunResult.permissionLost(message)
                lastRunResult = result
                return result
            }
            let result = AutoBackupRunResult.skippedNoFolder
            lastRunResult = result
            return result
        }

        isRunningBackup = true
        defer { isRunningBackup = false }

        // Probe folder access off the main actor first so real permission loss fails fast before archiving.
        let probeOutcome = await Task.detached(priority: .utility) {
            BackupFolderIO.resolveAndProbe(bookmarkData: bookmark)
        }.value

        let activeBookmark: Data
        switch probeOutcome {
        case .accessible(let label, let refreshedBookmark):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
                activeBookmark = refreshedBookmark
            } else {
                activeBookmark = bookmark
            }
            let effectiveLabel = label ?? scheduleState.folderLabel
            if scheduleState.lastAutoOutcome == .permissionLost || scheduleState.folderLabel != effectiveLabel {
                scheduleState.markAuthorized(folderLabel: effectiveLabel, bookmarkData: nil)
                persistScheduleState()
            }
        case .permissionLost(let message):
            markPermissionLost(message)
            let result = AutoBackupRunResult.permissionLost(message)
            lastRunResult = result
            return result
        case .transientFailure(let message):
            scheduleState.recordAutoFailure(error: message)
            persistScheduleState()
            let result = AutoBackupRunResult.failed(message)
            lastRunResult = result
            return result
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-auto-backup-\(UUID().uuidString)", isDirectory: true)
        let fileName = AppBackupSpec.autoFileName(createdAtMs: nowMs)
        let tempZipURL = tempDir.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manifest: AppBackupManifest
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            manifest = try await engine.exportBackup(kind: .auto, appInfo: appInfo, to: tempZipURL)
        } catch {
            let msg = String(describing: error)
            scheduleState.recordAutoFailure(error: msg)
            persistScheduleState()
            let result = AutoBackupRunResult.failed(msg)
            lastRunResult = result
            return result
        }

        let writeOutcome = await Task.detached(priority: .utility) {
            BackupFolderIO.copyAndRotateBackup(
                tempZipURL: tempZipURL,
                fileName: fileName,
                bookmarkData: activeBookmark,
                engine: engine,
                retention: AppBackupSpec.autoBackupRetention
            )
        }.value

        switch writeOutcome {
        case .succeeded(let prunedCount, let pruneWarning, let refreshedBookmark):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
            }
            lastPruneWarning = pruneWarning
            scheduleState.recordAutoSuccess(atMs: nowMs)
            persistScheduleState()
            let result = AutoBackupRunResult.succeeded(
                fileName: fileName,
                prunedCount: prunedCount,
                manifest: manifest
            )
            lastRunResult = result
            return result
        case .permissionLost(let message):
            markPermissionLost(message)
            let result = AutoBackupRunResult.permissionLost(message)
            lastRunResult = result
            return result
        case .failed(let message):
            scheduleState.recordAutoFailure(error: message)
            persistScheduleState()
            let result = AutoBackupRunResult.failed(message)
            lastRunResult = result
            return result
        }
    }

    // MARK: - Helpers

    private func markPermissionLost(_ message: String) {
        scheduleState.markPermissionLost(error: message)
        persistScheduleState()
    }

    private func persistScheduleState() {
        var sanitized = scheduleState
        sanitized.folderBookmarkData = nil
        if let encoded = try? JSONEncoder().encode(sanitized) {
            userDefaults.set(encoded, forKey: scheduleKey)
        }
    }
}
