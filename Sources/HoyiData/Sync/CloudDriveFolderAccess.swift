import Foundation

/// Safe, FileProvider-friendly folder authorization, read/write probing, bookmark creation,
/// and non-sensitive user-facing error formatting shared by iCloud Drive sync and external auto-backup.
///
/// Key iOS/iPadOS FileProvider invariants:
/// - Never invokes bare `lstat` before `NSFileCoordinator`, because an unmaterialized iCloud Drive
///   folder can return `ENOENT` or fail until coordinated.
/// - Runs inside `NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt:options:.forMerging)`
///   with a hard timeout (default 10s) that cancels coordination and throws `downloadTimeout`
///   instead of hanging indefinitely on unmaterialized FileProvider folders.
/// - Verifies directory/non-symlink status via Foundation `resourceValues(forKeys:)`.
/// - Verifies writability with non-atomic direct write (`options: []`) and immediate cleanup,
///   falling back once from a hidden dot-file to a regular `.tmp` file if the FileProvider rejects
///   hidden dotfiles (avoiding `.atomic` hidden temp dirs & `rename` rejected by FileProvider).
/// - Creates security-scoped bookmarks with `.minimalBookmark` and falls back to `[]` when needed.
public enum CloudDriveFolderAccess {
    /// Hard upper bound for FileProvider-backed `NSFileCoordinator` folder probes.
    public static let defaultCoordinatorTimeoutSeconds: TimeInterval = 10.0

    public struct AuthorizedFolder: Equatable, Sendable {
        public let bookmarkData: Data
        public let displayName: String

        public init(bookmarkData: Data, displayName: String) {
            self.bookmarkData = bookmarkData
            self.displayName = displayName
        }
    }

    /// Synchronously validates that `folderURL` is a real (non-symlink), readable, writable directory
    /// using `NSFileCoordinator` with hard timeout cancellation so unmaterialized FileProvider folders
    /// never hang indefinitely.
    ///
    /// - Important: Call off `@MainActor` (or use `probeFolderReadWriteAsync(at:)`).
    public static func probeFolderReadWrite(
        at folderURL: URL,
        timeoutSeconds: TimeInterval = defaultCoordinatorTimeoutSeconds
    ) throws {
        try coordinateFolderProbe(
            at: folderURL,
            timeoutSeconds: timeoutSeconds,
            coordinator: LiveProbeCoordinatorHandle(),
            probeOperation: { original, coordinated in
                try validateDirectoryAndNotSymlink(originalURL: original, coordinatedURL: coordinated)

                _ = try FileManager.default.contentsOfDirectory(
                    at: coordinated,
                    includingPropertiesForKeys: nil
                )

                try writeAndRemoveProbeFile(in: coordinated)
            }
        )
    }

    /// Executes `probeFolderReadWrite(at:timeoutSeconds:)` off the caller's actor so UI never blocks.
    public static func probeFolderReadWriteAsync(
        at folderURL: URL,
        timeoutSeconds: TimeInterval = defaultCoordinatorTimeoutSeconds
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            try probeFolderReadWrite(at: folderURL, timeoutSeconds: timeoutSeconds)
        }.value
    }

    /// Internal seam allowing deterministic unit testing of `NSFileCoordinator` timeout & cancellation.
    internal static func coordinateFolderProbe(
        at folderURL: URL,
        timeoutSeconds: TimeInterval,
        coordinator: any ProbeCoordinatorHandle,
        probeOperation: @escaping @Sendable (URL, URL) throws -> Void
    ) throws {
        let clampedTimeout = max(0.05, timeoutSeconds)
        let state = ProbeCoordinatorState()
        let semaphore = DispatchSemaphore(value: 0)

        DispatchQueue.global(qos: .userInitiated).async {
            var coordinatorError: NSError?
            var probeError: Error?
            coordinator.coordinateWriting(
                at: folderURL,
                options: .forMerging,
                error: &coordinatorError
            ) { coordinatedURL in
                guard !state.isTimedOut() else { return }
                do {
                    try probeOperation(folderURL, coordinatedURL)
                } catch {
                    probeError = error
                }
            }
            state.complete(coordinatorError: coordinatorError, probeError: probeError)
            semaphore.signal()
        }

        let waitResult = semaphore.wait(timeout: .now() + clampedTimeout)
        if waitResult == .timedOut {
            state.markTimedOut()
            coordinator.cancel()
            throw CloudDriveSyncError.downloadTimeout("folder_probe_timeout")
        }

        if let error = state.takeError() {
            throw error
        }
    }

    /// Writes and immediately deletes a tiny non-atomic probe file (`options: []`),
    /// avoiding `.atomic` hidden temp directories and `rename` that some FileProvider volumes reject.
    /// If the hidden dot-file `.openhoyi-sync-probe-<uuid>` fails, falls back once to
    /// `openhoyi-sync-probe-<uuid>.tmp` and removes it immediately.
    internal static func writeAndRemoveProbeFile(
        in directoryURL: URL,
        writer: (Data, URL) throws -> Void = { try $0.write(to: $1, options: []) }
    ) throws {
        let payload = Data("ok".utf8)
        let token = UUID().uuidString
        let hiddenProbeURL = directoryURL.appendingPathComponent(".openhoyi-sync-probe-\(token)")
        do {
            defer {
                try? FileManager.default.removeItem(at: hiddenProbeURL)
            }
            try writer(payload, hiddenProbeURL)
            return
        } catch {
            let fallbackProbeURL = directoryURL.appendingPathComponent("openhoyi-sync-probe-\(token).tmp")
            defer {
                try? FileManager.default.removeItem(at: fallbackProbeURL)
            }
            try writer(payload, fallbackProbeURL)
        }
    }

    /// Creates a persistent bookmark for `url`, trying `.minimalBookmark` first and falling back to `[]`.
    public static func createBookmark(for url: URL) throws -> Data {
        do {
            return try url.bookmarkData(
                options: .minimalBookmark,
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch let minimalError {
            do {
                return try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            } catch {
                throw minimalError
            }
        }
    }

    /// Resolves a persisted bookmark back into a `URL` and stale flag.
    public static func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: data,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }

    /// Performs complete security-scoped authorization, coordinated read/write probe, and bookmark
    /// creation off `@MainActor` for a user-picked folder URL.
    ///
    /// - Parameters:
    ///   - url: Selected folder URL.
    ///   - alreadyAccessingSecurityScope: Pass `true` when the caller has already synchronously called
    ///     `startAccessingSecurityScopedResource()` inside `UIDocumentPickerDelegate.didPickDocumentsAt`
    ///     and owns the matching `stopAccessingSecurityScopedResource()` release. When `false`, this
    ///     function acquires and releases security-scoped access internally.
    ///   - probeTimeoutSeconds: Hard timeout for `NSFileCoordinator` folder probe (default 10s).
    public static func authorizeFolderAsync(
        url: URL,
        alreadyAccessingSecurityScope: Bool = false,
        probeTimeoutSeconds: TimeInterval = defaultCoordinatorTimeoutSeconds
    ) async throws -> AuthorizedFolder {
        try await authorizeFolderAsyncImpl(
            url: url,
            alreadyAccessingSecurityScope: alreadyAccessingSecurityScope,
            probeTimeoutSeconds: probeTimeoutSeconds,
            startScope: { $0.startAccessingSecurityScopedResource() },
            stopScope: { $0.stopAccessingSecurityScopedResource() }
        )
    }

    internal static func authorizeFolderAsyncImpl(
        url: URL,
        alreadyAccessingSecurityScope: Bool,
        probeTimeoutSeconds: TimeInterval = defaultCoordinatorTimeoutSeconds,
        startScope: @escaping @Sendable (URL) -> Bool,
        stopScope: @escaping @Sendable (URL) -> Void
    ) async throws -> AuthorizedFolder {
        try await Task.detached(priority: .userInitiated) {
            let acquiredLocally: Bool
            if alreadyAccessingSecurityScope {
                acquiredLocally = false
            } else {
                acquiredLocally = startScope(url)
            }
            defer {
                if acquiredLocally {
                    stopScope(url)
                }
            }

            try probeFolderReadWrite(at: url, timeoutSeconds: probeTimeoutSeconds)
            let bookmark = try createBookmark(for: url)
            let displayName = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            return AuthorizedFolder(bookmarkData: bookmark, displayName: displayName)
        }.value
    }

    /// Returns `true` when `url` points inside the process temporary directory (e.g. a
    /// non-in-place drag-and-drop copy) so folder authorization never binds a transient `/tmp/` path.
    public static func isInsideTemporaryDirectory(
        _ url: URL,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) -> Bool {
        let candidate = url.standardizedFileURL.resolvingSymlinksInPath().path
        let tempRoot = temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath().path
        let normalizedRoot = tempRoot.hasSuffix("/") ? String(tempRoot.dropLast()) : tempRoot
        guard !normalizedRoot.isEmpty else { return false }
        return candidate == normalizedRoot || candidate.hasPrefix(normalizedRoot + "/")
    }

    /// Resolves the app-owned auto-backup folder strictly isolated by runtime mode:
    /// - `.live`: `<Documents>/OpenHOYI-AutoBackups` (visible in Apple Files app under `OpenHOYI`
    ///   when `UIFileSharingEnabled = true`, strictly outside `StorageSandbox` and resilient to
    ///   container UUID shifts across re-signing).
    /// - `.mock`: `<mock-sandbox>/auto-backups` (never touches live `Documents/`).
    public static func appDocumentsAutoBackupDirectory(
        mode: AppRuntimeMode,
        sandbox: StorageSandbox,
        fileManager: FileManager = .default
    ) throws -> URL {
        switch mode {
        case .live:
            let docs = try fileManager.url(
                for: .documentDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            return docs.appendingPathComponent("OpenHOYI-AutoBackups", isDirectory: true)
        case .mock:
            return sandbox.rootDirectory.appendingPathComponent("auto-backups", isDirectory: true)
        }
    }

    /// Validates that neither `originalURL` nor `coordinatedURL` is a symlink and that the target is a directory.
    /// Must be invoked inside an `NSFileCoordinator` block when targeting FileProvider volumes.
    public static func validateDirectoryAndNotSymlink(
        originalURL: URL,
        coordinatedURL: URL
    ) throws {
        var originalCheck = originalURL
        originalCheck.removeAllCachedResourceValues()
        if let originalValues = try? originalCheck.resourceValues(forKeys: [.isSymbolicLinkKey]),
           originalValues.isSymbolicLink == true {
            throw CloudDriveSyncError.symlinkDetected(originalURL.lastPathComponent)
        }

        var coordinatedCheck = coordinatedURL
        coordinatedCheck.removeAllCachedResourceValues()
        let values = try coordinatedCheck.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw CloudDriveSyncError.symlinkDetected(coordinatedURL.lastPathComponent)
        }
        guard values.isDirectory == true else {
            throw CloudDriveSyncError.notADirectory(coordinatedURL.lastPathComponent)
        }
    }

    public static func isPermissionError(_ error: Error) -> Bool {
        if let syncErr = error as? CloudDriveSyncError {
            switch syncErr {
            case .permissionLost, .symlinkDetected, .notADirectory:
                return true
            default:
                return false
            }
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

    /// Returns a compact, path-free error code summary safe to display in UI (never leaks local paths or secrets).
    public static func nonSensitiveErrorCodeSummary(for error: Error) -> String {
        if let syncErr = error as? CloudDriveSyncError {
            switch syncErr {
            case .symlinkDetected: return "SYMLINK"
            case .notADirectory: return "NOT_DIR"
            case .permissionLost: return "NO_ACCESS"
            case .mockSandboxForbidden: return "MOCK_MODE"
            case .extractionActive: return "EXTRACTION_ACTIVE"
            case .invalidDeviceId: return "INVALID_DEVICE"
            case .pathTraversalDetected: return "INVALID_PATH"
            case .unsupportedSchemaVersion(let v): return "SCHEMA_\(v)"
            case .corruptedPayload: return "BAD_FORMAT"
            case .downloadTimeout: return "CLOUD_TIMEOUT"
            case .ioError: return "IO_ERROR"
            }
        }

        let nsError = error as NSError
        var parts = ["\(nsError.domain) \(nsError.code)"]
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain != nsError.domain || underlying.code != nsError.code {
            parts.append("\(underlying.domain) \(underlying.code)")
        }
        return parts.joined(separator: " / ")
    }

    /// Produces a concise, plain-language folder selection error with a non-sensitive system error code.
    public static func userFacingFolderErrorMessage(
        for error: Error,
        localeIsZh: Bool
    ) -> String {
        if let syncErr = error as? CloudDriveSyncError {
            switch syncErr {
            case .symlinkDetected:
                return localeIsZh
                    ? "不能选择快捷方式或替身文件夹，请选择真实文件夹。"
                    : "Aliases or symbolic links cannot be used. Please choose a real folder."
            case .notADirectory:
                return localeIsZh
                    ? "所选项目不是文件夹，请进入目标子文件夹后再点右上角“打开”。"
                    : "The selected item is not a folder. Open your target subfolder and tap \"Open\"."
            case .downloadTimeout:
                return localeIsZh
                    ? "等待 iCloud 目录响应超时（10 秒）。请确认网络正常，或先在“文件”App 中打开该文件夹后再试。（CLOUD_TIMEOUT）"
                    : "Timed out waiting for iCloud Drive (10s). Check your connection or open the folder once in the Files app, then try again. (CLOUD_TIMEOUT)"
            default:
                break
            }
        }

        let code = nonSensitiveErrorCodeSummary(for: error)
        if isPermissionError(error) {
            return localeIsZh
                ? "无法读写所选目录。请进入 iCloud 云盘内的具体子文件夹（不要只停留在顶层目录），再点右上角“打开”。（\(code)）"
                : "Unable to read or write the selected folder. Enter a specific subfolder inside iCloud Drive and tap \"Open\". (\(code))"
        }
        return localeIsZh
            ? "目录授权未能完成，请稍后重试或新建一个 iCloud 子文件夹后再选。（\(code)）"
            : "Could not authorize this folder. Please try again or create a new iCloud subfolder. (\(code))"
    }
}

// MARK: - Timeout-Guarded Coordinator Support

internal protocol ProbeCoordinatorHandle: Sendable {
    func coordinateWriting(
        at url: URL,
        options: NSFileCoordinator.WritingOptions,
        error outError: NSErrorPointer,
        byAccessor writer: (URL) -> Void
    )
    func cancel()
}

private final class LiveProbeCoordinatorHandle: ProbeCoordinatorHandle, @unchecked Sendable {
    private let coordinator = NSFileCoordinator(filePresenter: nil)

    func coordinateWriting(
        at url: URL,
        options: NSFileCoordinator.WritingOptions,
        error outError: NSErrorPointer,
        byAccessor writer: (URL) -> Void
    ) {
        coordinator.coordinate(writingItemAt: url, options: options, error: outError, byAccessor: writer)
    }

    func cancel() {
        coordinator.cancel()
    }
}

private final class ProbeCoordinatorState: @unchecked Sendable {
    private let lock = NSLock()
    private var timedOut: Bool = false
    private var coordinatorError: NSError?
    private var probeError: Error?

    func markTimedOut() {
        lock.withLock {
            timedOut = true
        }
    }

    func isTimedOut() -> Bool {
        lock.withLock { timedOut }
    }

    func complete(coordinatorError: NSError?, probeError: Error?) {
        lock.withLock {
            self.coordinatorError = coordinatorError
            self.probeError = probeError
        }
    }

    func takeError() -> Error? {
        lock.withLock {
            coordinatorError ?? probeError
        }
    }
}
