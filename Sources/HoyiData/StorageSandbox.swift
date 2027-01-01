import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

public enum AppRuntimeMode: String, Codable, Equatable, Sendable {
    case live
    case mock
}

public enum StorageSandboxError: Error, Equatable, Sendable {
    case symlinkPath(String)
    case directoryUnavailable(String)
}

/// Strictly isolates live runtime storage (`<base>/live/`) from mock sandbox storage
/// (`<base>/mock-sandbox/`), ensuring mock operations can never create or mutate live files.
public struct StorageSandbox: Equatable, Sendable {
    public static let appNamespace = "OpenHoyi"
    public static let liveFolderName = "live"
    public static let mockFolderName = "mock-sandbox"

    public let mode: AppRuntimeMode
    public let baseDirectory: URL
    public let rootDirectory: URL

    public var preferencesDirectory: URL { rootDirectory.appendingPathComponent("prefs", isDirectory: true) }
    public var filesDirectory: URL { rootDirectory.appendingPathComponent("files", isDirectory: true) }
    public var backgroundsDirectory: URL { rootDirectory.appendingPathComponent("page-backgrounds", isDirectory: true) }
    public var historyDirectory: URL { rootDirectory.appendingPathComponent("history", isDirectory: true) }
    public var samplesDirectory: URL { rootDirectory.appendingPathComponent("shot_samples", isDirectory: true) }
    public var tracesDirectory: URL { rootDirectory.appendingPathComponent("traces", isDirectory: true) }
    public var crashesDirectory: URL { rootDirectory.appendingPathComponent("crashes", isDirectory: true) }
    public var recoveryDirectory: URL { rootDirectory.appendingPathComponent("recovery", isDirectory: true) }
    public var backupsDirectory: URL { rootDirectory.appendingPathComponent("backups", isDirectory: true) }
    public var exportsDirectory: URL { rootDirectory.appendingPathComponent("exports", isDirectory: true) }
    public var aiDirectory: URL { rootDirectory.appendingPathComponent("ai", isDirectory: true) }
    public var networkDirectory: URL { rootDirectory.appendingPathComponent("network", isDirectory: true) }
    public var shotMediaDirectory: URL { rootDirectory.appendingPathComponent("shot_media", isDirectory: true) }
    public var blindCuppingDirectory: URL { rootDirectory.appendingPathComponent("blind_cupping_v1", isDirectory: true) }
    public var coffeeHubCacheDirectory: URL { rootDirectory.appendingPathComponent("coffeehub_cache", isDirectory: true) }

    public var keychainServiceSuffix: String {
        switch mode {
        case .live: return Self.liveFolderName
        case .mock: return Self.mockFolderName
        }
    }

    public init(mode: AppRuntimeMode, baseDirectory: URL) {
        let base = baseDirectory.standardizedFileURL
        self.mode = mode
        self.baseDirectory = base
        let folder = mode == .live ? Self.liveFolderName : Self.mockFolderName
        self.rootDirectory = base.appendingPathComponent(folder, isDirectory: true).standardizedFileURL
    }

    public static func applicationSupport(
        mode: AppRuntimeMode,
        fileManager: FileManager = .default
    ) throws -> StorageSandbox {
        let appSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let namespaceURL = appSupport.appendingPathComponent(appNamespace, isDirectory: true)
        return StorageSandbox(mode: mode, baseDirectory: namespaceURL)
    }

    public var allSubdirectories: [URL] {
        [
            preferencesDirectory,
            filesDirectory,
            backgroundsDirectory,
            historyDirectory,
            samplesDirectory,
            tracesDirectory,
            crashesDirectory,
            recoveryDirectory,
            backupsDirectory,
            exportsDirectory,
            aiDirectory,
            networkDirectory,
            shotMediaDirectory,
            blindCuppingDirectory,
            coffeeHubCacheDirectory,
        ]
    }

    public func prepareDirectories(fileManager: FileManager = .default) throws {
        try ensurePrivateDirectory(rootDirectory, fileManager: fileManager)
        for directory in allSubdirectories {
            try ensurePrivateDirectory(directory, fileManager: fileManager)
        }
        try hardenBackupExcludedDirectory(aiDirectory)
        try hardenBackupExcludedDirectory(networkDirectory)
        try hardenBackupExcludedDirectory(shotMediaDirectory)
        try hardenBackupExcludedDirectory(blindCuppingDirectory)
        try hardenBackupExcludedDirectory(coffeeHubCacheDirectory)
    }

    public func contains(_ url: URL) -> Bool {
        let rootPath = rootDirectory.standardizedFileURL.path
        let candidatePath = url.standardizedFileURL.path
        return candidatePath == rootPath || candidatePath.hasPrefix(rootPath + "/")
    }

    /// Returns a Keychain-backed vault for `.live` mode and an isolated in-memory vault for `.mock` mode.
    public func makeCredentialVault(baseService: String = "io.openhoyi.ipad") -> any CredentialVault {
        switch mode {
        case .live:
            return KeychainCredentialVault(service: "\(baseService).\(keychainServiceSuffix)")
        case .mock:
            return InMemoryCredentialVault()
        }
    }

    private func ensurePrivateDirectory(_ url: URL, fileManager: FileManager) throws {
        var st = stat()
        if lstat(url.path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw StorageSandboxError.symlinkPath(url.path)
            }
            if (st.st_mode & S_IFMT) != S_IFDIR {
                throw StorageSandboxError.directoryUnavailable(url.path)
            }
            return
        }
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = chmod(url.path, S_IRWXU)
    }

    private func hardenBackupExcludedDirectory(_ url: URL) throws {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            throw StorageSandboxError.directoryUnavailable(url.path)
        }
        if (st.st_mode & S_IFMT) == S_IFLNK {
            throw StorageSandboxError.symlinkPath(url.path)
        }
        guard (st.st_mode & S_IFMT) == S_IFDIR else {
            throw StorageSandboxError.directoryUnavailable(url.path)
        }
        if (st.st_mode & 0o777) != 0o700 {
            guard chmod(url.path, S_IRWXU) == 0 else {
                throw StorageSandboxError.directoryUnavailable(url.path)
            }
        }
        var mutableURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutableURL.setResourceValues(values)
    }
}
