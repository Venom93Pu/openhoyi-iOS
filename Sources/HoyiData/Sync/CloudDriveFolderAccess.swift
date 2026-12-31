import Foundation

/// Safe, FileProvider-friendly folder authorization, read/write probing, bookmark creation,
/// and non-sensitive user-facing error formatting shared by iCloud Drive sync and external auto-backup.
///
/// Key iOS/iPadOS FileProvider invariants:
/// - Never invokes bare `lstat` before `NSFileCoordinator`, because an unmaterialized iCloud Drive
///   folder can return `ENOENT` or fail until coordinated.
/// - Always runs inside `NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt:options:.forMerging)`
///   and verifies directory/non-symlink status via Foundation `resourceValues(forKeys:)`.
/// - Verifies writability with Foundation atomic write (`Data.write(to:options:.atomic)`) and cleanup
///   instead of bare POSIX `open(..., O_NOFOLLOW)`, which some FileProvider volumes reject.
/// - Creates security-scoped bookmarks with `.minimalBookmark` and falls back to `[]` when needed.
public enum CloudDriveFolderAccess {
    public struct AuthorizedFolder: Equatable, Sendable {
        public let bookmarkData: Data
        public let displayName: String

        public init(bookmarkData: Data, displayName: String) {
            self.bookmarkData = bookmarkData
            self.displayName = displayName
        }
    }

    /// Synchronously validates that `folderURL` is a real (non-symlink), readable, writable directory
    /// using `NSFileCoordinator` first so FileProvider-backed iCloud Drive directories materialize cleanly.
    ///
    /// - Important: Call off `@MainActor` (or use `probeFolderReadWriteAsync(at:)`).
    public static func probeFolderReadWrite(at folderURL: URL) throws {
        var coordinatorError: NSError?
        var probeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: folderURL, options: .forMerging, error: &coordinatorError) { coordinatedURL in
            do {
                try validateDirectoryAndNotSymlink(originalURL: folderURL, coordinatedURL: coordinatedURL)

                _ = try FileManager.default.contentsOfDirectory(
                    at: coordinatedURL,
                    includingPropertiesForKeys: nil
                )

                let probeURL = coordinatedURL.appendingPathComponent(".openhoyi-sync-probe-\(UUID().uuidString)")
                defer {
                    try? FileManager.default.removeItem(at: probeURL)
                }
                try Data("ok".utf8).write(to: probeURL, options: .atomic)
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

    /// Executes `probeFolderReadWrite(at:)` off the caller's actor so UI never blocks on FileProvider XPC.
    public static func probeFolderReadWriteAsync(at folderURL: URL) async throws {
        try await Task.detached(priority: .userInitiated) {
            try probeFolderReadWrite(at: folderURL)
        }.value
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
    public static func authorizeFolderAsync(url: URL) async throws -> AuthorizedFolder {
        try await Task.detached(priority: .userInitiated) {
            let accessing = url.startAccessingSecurityScopedResource()
            defer {
                if accessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            try probeFolderReadWrite(at: url)
            let bookmark = try createBookmark(for: url)
            let displayName = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
            return AuthorizedFolder(bookmarkData: bookmark, displayName: displayName)
        }.value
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
