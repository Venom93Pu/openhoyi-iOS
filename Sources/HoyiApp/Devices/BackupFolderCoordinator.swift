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

        try probeFolderReadWrite(at: url)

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

    func refreshAccessStatus(nowMs: Int64) -> Bool {
        _ = nowMs
        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if scheduleState.folderLabel != nil || scheduleState.autoEnabled {
                markPermissionLost("Backup folder bookmark missing")
            }
            return false
        }

        do {
            let resolved = try resolveBookmark(bookmark)
            let accessing = resolved.url.startAccessingSecurityScopedResource()
            defer {
                if accessing { resolved.url.stopAccessingSecurityScopedResource() }
            }

            try probeFolderReadWrite(at: resolved.url)

            if resolved.isStale,
               let refreshed = try? resolved.url.bookmarkData(
                   options: .minimalBookmark,
                   includingResourceValuesForKeys: nil,
                   relativeTo: nil
               ) {
                userDefaults.set(refreshed, forKey: bookmarkKey)
            }

            let label = resolved.url.lastPathComponent.isEmpty
                ? scheduleState.folderLabel
                : resolved.url.lastPathComponent
            if scheduleState.lastAutoOutcome == .permissionLost || scheduleState.folderLabel != label {
                scheduleState.markAuthorized(folderLabel: label, bookmarkData: nil)
                persistScheduleState()
            }
            return true
        } catch {
            markPermissionLost(String(describing: error))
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
    }

    func runAutoBackupIfDue(
        engine: AppBackupEngine,
        appInfo: AppBackupAppInfo,
        isDeviceOperationActive: Bool,
        nowMs: Int64
    ) async -> AutoBackupRunResult {
        guard !isDeviceOperationActive else {
            let result = AutoBackupRunResult.skippedDeviceActive
            lastRunResult = result
            return result
        }
        guard userDefaults.data(forKey: bookmarkKey)?.isEmpty == false else {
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
        guard !isDeviceOperationActive else {
            let result = AutoBackupRunResult.skippedDeviceActive
            lastRunResult = result
            return result
        }
        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if scheduleState.folderLabel != nil || scheduleState.autoEnabled {
                markPermissionLost("Backup folder bookmark missing")
                let result = AutoBackupRunResult.permissionLost("Backup folder bookmark missing")
                lastRunResult = result
                return result
            }
            let result = AutoBackupRunResult.skippedNoFolder
            lastRunResult = result
            return result
        }

        isRunningBackup = true
        defer { isRunningBackup = false }

        // Probe folder access first so permission loss fails fast before building the archive.
        guard refreshAccessStatus(nowMs: nowMs) else {
            let message = scheduleState.lastAutoError ?? "Backup folder permission lost"
            let result = AutoBackupRunResult.permissionLost(message)
            lastRunResult = result
            return result
        }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-auto-backup-\(UUID().uuidString)", isDirectory: true)
        let fileName = AppBackupSpec.autoFileName(createdAtMs: nowMs)
        let tempZipURL = tempDir.appendingPathComponent(fileName)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manifest: AppBackupManifest
        let zipData: Data
        do {
            try FileManager.default.createDirectory(
                at: tempDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            manifest = try await engine.exportBackup(kind: .auto, appInfo: appInfo, to: tempZipURL)
            zipData = try Data(contentsOf: tempZipURL, options: [.mappedIfSafe])
        } catch {
            let msg = String(describing: error)
            scheduleState.recordAutoFailure(error: msg)
            persistScheduleState()
            let result = AutoBackupRunResult.failed(msg)
            lastRunResult = result
            return result
        }

        let latestBookmark = userDefaults.data(forKey: bookmarkKey) ?? bookmark
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try resolveBookmark(latestBookmark)
        } catch {
            let msg = String(describing: error)
            markPermissionLost(msg)
            let result = AutoBackupRunResult.permissionLost(msg)
            lastRunResult = result
            return result
        }

        let accessing = resolved.url.startAccessingSecurityScopedResource()
        defer {
            if accessing { resolved.url.stopAccessingSecurityScopedResource() }
        }

        do {
            try probeFolderReadWrite(at: resolved.url)
            let destinationURL = resolved.url.appendingPathComponent(fileName)
            try coordinatedAtomicWrite(data: zipData, to: destinationURL)
            let pruned = try engine.pruneAutoBackups(
                in: resolved.url,
                retention: AppBackupSpec.autoBackupRetention
            )
            scheduleState.recordAutoSuccess(atMs: nowMs)
            persistScheduleState()
            let result = AutoBackupRunResult.succeeded(
                fileName: fileName,
                prunedCount: pruned.count,
                manifest: manifest
            )
            lastRunResult = result
            return result
        } catch let folderError as BackupFolderError {
            let msg = String(describing: folderError)
            markPermissionLost(msg)
            let result = AutoBackupRunResult.permissionLost(msg)
            lastRunResult = result
            return result
        } catch {
            let msg = String(describing: error)
            scheduleState.recordAutoFailure(error: msg)
            persistScheduleState()
            let result = AutoBackupRunResult.failed(msg)
            lastRunResult = result
            return result
        }
    }

    // MARK: - Helpers

    private func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }

    private func probeFolderReadWrite(at folderURL: URL) throws {
        var st = stat()
        if lstat(folderURL.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw BackupFolderError.symlinkDetected
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR else {
                throw BackupFolderError.notADirectory
            }
        } else {
            throw BackupFolderError.accessDenied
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
                    throw BackupFolderError.notWritable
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
            throw probeError is BackupFolderError ? probeError : BackupFolderError.accessDenied
        }
    }

    private func coordinatedAtomicWrite(data: Data, to destinationURL: URL) throws {
        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: destinationURL, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                var st = stat()
                if lstat(coordinatedURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
                    throw BackupFolderError.symlinkDetected
                }
                try data.write(to: coordinatedURL, options: [.atomic])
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
