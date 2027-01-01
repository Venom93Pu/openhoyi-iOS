import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Native Private-Scope Ubiquity Availability & Config Inspection

/// Runtime availability status for the optional paid Apple Developer shared private-scope
/// Ubiquity Container (`NSUbiquitousContainerIsDocumentScopePublic = false`).
///
/// Free self-signed open-source builds keep placeholder `com.example.` defaults (or omit
/// entitlements), causing `isAvailable == false` so the app seamlessly stays on zero-entitlement
/// manual folder sync.
public struct NativeUbiquityContainerAvailability: Equatable, Sendable {
    public let configuredIdentifier: String?
    public let isPlaceholderConfiguration: Bool
    public let containerRootURL: URL?

    public var isAvailable: Bool {
        configuredIdentifier != nil && !isPlaceholderConfiguration && containerRootURL != nil
    }

    /// Private root for `coffee-hub/v1/` (directly under Ubiquity root, NEVER inside `Documents/`).
    public var coffeeHubV1RootURL: URL? {
        containerRootURL?.appendingPathComponent(CoffeeHubSyncSpec.containerSubpath, isDirectory: true)
    }

    /// Private root for `openhoyi/v1/` (directly under Ubiquity root, NEVER inside `Documents/`).
    public var openHoyiV1RootURL: URL? {
        containerRootURL?.appendingPathComponent(CoffeeHubSyncSpec.openHoyiContainerSubpath, isDirectory: true)
    }

    public init(
        configuredIdentifier: String?,
        isPlaceholderConfiguration: Bool,
        containerRootURL: URL?
    ) {
        self.configuredIdentifier = configuredIdentifier
        self.isPlaceholderConfiguration = isPlaceholderConfiguration
        self.containerRootURL = containerRootURL
    }
}

public enum NativeUbiquityContainerAccess {
    public static let infoPlistContainerKey = "OpenHoyiSharedICloudContainer"
    public static let requiredMetadataSearchScopes: [String] = [NSMetadataQueryUbiquitousDataScope]

    /// Returns `true` if the identifier is empty, contains unresolved Xcode `$(...)` variables,
    /// is syntactically invalid, or uses open-source template placeholders (`com.example.`,
    /// `com.yourteam.`, `your_personal_team_id`) matching `SharedAiKeychainAvailability`.
    public static func isPlaceholderIdentifier(_ raw: String?) -> Bool {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return true
        }
        if trimmed.contains("$(") || trimmed.contains(")") { return true }
        let lowered = trimmed.lowercased()
        if lowered == "com.example"
            || lowered.contains("com.example.")
            || lowered.hasSuffix(".example")
            || lowered.contains("com.yourteam.")
            || lowered.contains("your_personal_team_id") {
            return true
        }
        guard trimmed.contains("."),
              !trimmed.hasPrefix("."),
              !trimmed.hasSuffix("."),
              !trimmed.contains("..") else {
            return true
        }
        for scalar in trimmed.unicodeScalars {
            let value = scalar.value
            let isAlphaNum = (48...57).contains(value)
                || (65...90).contains(value)
                || (97...122).contains(value)
            let isPunct = value == 46 || value == 45 || value == 95 // '.', '-', '_'
            if !(isAlphaNum || isPunct) {
                return true
            }
        }
        return false
    }

    /// Resolves the private-scope Ubiquity container root strictly via
    /// `FileManager.default.url(forUbiquityContainerIdentifier:)` (NEVER appending `Documents/`).
    public static func resolveAvailability(
        explicitIdentifier: String? = nil,
        bundle: Bundle = .main,
        ubiquityURLResolver: @Sendable (String) -> URL? = { id in
            FileManager.default.url(forUbiquityContainerIdentifier: id)
        }
    ) -> NativeUbiquityContainerAvailability {
        let rawId = explicitIdentifier
            ?? (bundle.object(forInfoDictionaryKey: infoPlistContainerKey) as? String)
        let trimmed = rawId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let configured = (trimmed?.isEmpty == false) ? trimmed : nil
        let placeholder = isPlaceholderIdentifier(configured)
        guard let id = configured, !placeholder else {
            return NativeUbiquityContainerAvailability(
                configuredIdentifier: configured,
                isPlaceholderConfiguration: true,
                containerRootURL: nil
            )
        }
        guard let resolvedRoot = ubiquityURLResolver(id)?.standardizedFileURL else {
            return NativeUbiquityContainerAvailability(
                configuredIdentifier: id,
                isPlaceholderConfiguration: false,
                containerRootURL: nil
            )
        }
        return NativeUbiquityContainerAvailability(
            configuredIdentifier: id,
            isPlaceholderConfiguration: false,
            containerRootURL: resolvedRoot
        )
    }

    /// Ensures the given URL never points inside `Documents/` when targeting the hidden private scope.
    public static func isHiddenPrivateScopeRoot(_ containerRootURL: URL) -> Bool {
        containerRootURL.standardizedFileURL.lastPathComponent != "Documents"
    }
}

// MARK: - Container Transport Abstraction

public enum CoffeeHubTransportReadOutcome: Equatable, Sendable {
    case data(Data)
    case missing
    case pendingDownload
}

public struct CoffeeHubDirectoryEntry: Equatable, Sendable {
    public let logicalName: String
    public let relativePath: String
    public let isDirectory: Bool
    public let isPlaceholder: Bool

    public init(
        logicalName: String,
        relativePath: String,
        isDirectory: Bool,
        isPlaceholder: Bool
    ) {
        self.logicalName = logicalName
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.isPlaceholder = isPlaceholder
    }
}

public protocol CoffeeHubContainerTransport: Sendable {
    var rootDescription: String { get }
    var rootURL: URL { get }
    func ensureDirectory(relativePath: String) async throws
    func listEntries(in relativePath: String) async throws -> [CoffeeHubDirectoryEntry]
    func fileExistsOrPlaceholder(relativePath: String) async throws -> Bool
    func readFile(relativePath: String, maxBytes: Int) async throws -> CoffeeHubTransportReadOutcome
    func writeFileAtomic(_ data: Data, relativePath: String) async throws
    @discardableResult
    func writeFileIfMissing(_ data: Data, relativePath: String) async throws -> Bool
}

// MARK: - Coordinated Filesystem Transport Base

internal enum CoffeeHubCoordinatedTransportCore {
    static func resolveSafeURL(rootURL: URL, relativePath: String) throws -> URL {
        guard CoffeeHubSyncSpec.isSafeRelativePath(relativePath) else {
            throw CoffeeHubBridgeError.unsafePath(relativePath)
        }
        let base = rootURL.standardizedFileURL
        let candidate = base.appendingPathComponent(relativePath).standardizedFileURL
        let basePath = base.path
        let candidatePath = candidate.path
        guard candidatePath == basePath || candidatePath.hasPrefix(basePath + "/") else {
            throw CoffeeHubBridgeError.unsafePath(relativePath)
        }
        return candidate
    }

    static func verifyNoSymlinkChain(rootURL: URL, relativePath: String) throws {
        let base = rootURL.standardizedFileURL
        try rejectSymlinkIfPresent(at: base, label: base.lastPathComponent)
        var current = base
        for segment in relativePath.split(separator: "/") {
            current = current.appendingPathComponent(String(segment))
            try rejectSymlinkIfPresent(at: current, label: String(segment))
        }
        let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: current)
        try rejectSymlinkIfPresent(at: placeholder, label: placeholder.lastPathComponent)
    }

    static func rejectSymlinkIfPresent(at url: URL, label: String) throws {
        var checkURL = url
        checkURL.removeAllCachedResourceValues()
        if let vals = try? checkURL.resourceValues(forKeys: [.isSymbolicLinkKey]),
           vals.isSymbolicLink == true {
            throw CoffeeHubBridgeError.symlinkDetected(label)
        }
        var st = stat()
        if lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK {
            throw CoffeeHubBridgeError.symlinkDetected(label)
        }
    }

    static func ensureDirectory(rootURL: URL, relativePath: String) throws {
        let target = try resolveSafeURL(rootURL: rootURL, relativePath: relativePath)
        try verifyNoSymlinkChain(rootURL: rootURL, relativePath: relativePath)
        var coordinatorError: NSError?
        var fsError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: target, options: .forMerging, error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: target, label: relativePath)
                try rejectSymlinkIfPresent(at: coordinatedURL, label: relativePath)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                if let vals = try? checkURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                    if vals.isSymbolicLink == true {
                        throw CoffeeHubBridgeError.symlinkDetected(relativePath)
                    }
                    if vals.isDirectory == true {
                        return
                    }
                    throw CoffeeHubBridgeError.ioError("\(relativePath) is not a directory")
                }
                try FileManager.default.createDirectory(
                    at: coordinatedURL,
                    withIntermediateDirectories: true
                )
            } catch {
                fsError = error
            }
        }
        if let coordinatorError { throw CoffeeHubBridgeError.ioError(coordinatorError.localizedDescription) }
        if let fsError {
            if let bridgeErr = fsError as? CoffeeHubBridgeError { throw bridgeErr }
            throw CoffeeHubBridgeError.ioError(fsError.localizedDescription)
        }
    }

    static func listEntries(rootURL: URL, relativePath: String) throws -> [CoffeeHubDirectoryEntry] {
        let target = try resolveSafeURL(rootURL: rootURL, relativePath: relativePath)
        try verifyNoSymlinkChain(rootURL: rootURL, relativePath: relativePath)

        var coordinatorError: NSError?
        var readError: Error?
        var rawNames: [String] = []
        var missingDir = false
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: target, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: target, label: relativePath)
                try rejectSymlinkIfPresent(at: coordinatedURL, label: relativePath)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                let vals = try checkURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if vals.isSymbolicLink == true {
                    throw CoffeeHubBridgeError.symlinkDetected(relativePath)
                }
                guard vals.isDirectory == true else {
                    throw CoffeeHubBridgeError.ioError("\(relativePath) is not a directory")
                }
                let children = try FileManager.default.contentsOfDirectory(
                    at: coordinatedURL,
                    includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]
                )
                rawNames = children.map(\.lastPathComponent)
            } catch {
                let nsErr = error as NSError
                let isMissing = (nsErr.domain == NSCocoaErrorDomain
                    && (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError))
                    || (nsErr.domain == NSPOSIXErrorDomain && Int32(nsErr.code) == ENOENT)
                if isMissing {
                    missingDir = true
                } else {
                    readError = error
                }
            }
        }
        if let coordinatorError {
            if coordinatorError.domain == NSCocoaErrorDomain
                && (coordinatorError.code == NSFileReadNoSuchFileError
                    || coordinatorError.code == NSFileNoSuchFileError) {
                return []
            }
            throw CoffeeHubBridgeError.ioError(coordinatorError.localizedDescription)
        }
        if missingDir { return [] }
        if let readError {
            if let bridgeErr = readError as? CoffeeHubBridgeError { throw bridgeErr }
            throw CoffeeHubBridgeError.ioError(readError.localizedDescription)
        }

        var byLogicalName: [String: CoffeeHubDirectoryEntry] = [:]
        for rawName in rawNames {
            if let logical = CloudDrivePlaceholderCodec.logicalNameFromICloudPlaceholder(rawName) {
                let entryRelPath = "\(relativePath)/\(logical)"
                if byLogicalName[logical] == nil {
                    byLogicalName[logical] = CoffeeHubDirectoryEntry(
                        logicalName: logical,
                        relativePath: entryRelPath,
                        isDirectory: false,
                        isPlaceholder: true
                    )
                }
            } else if !rawName.hasPrefix(".") && CloudDriveSyncSpec.isSafePathComponent(rawName) {
                let childURL = target.appendingPathComponent(rawName)
                var st = stat()
                let isDir: Bool
                if lstat(childURL.path, &st) == 0 {
                    isDir = (st.st_mode & S_IFMT) == S_IFDIR
                } else {
                    isDir = false
                }
                let entryRelPath = "\(relativePath)/\(rawName)"
                byLogicalName[rawName] = CoffeeHubDirectoryEntry(
                    logicalName: rawName,
                    relativePath: entryRelPath,
                    isDirectory: isDir,
                    isPlaceholder: false
                )
            }
        }
        return byLogicalName.values.sorted { $0.logicalName < $1.logicalName }
    }

    static func fileExistsOrPlaceholder(rootURL: URL, relativePath: String) throws -> Bool {
        let target = try resolveSafeURL(rootURL: rootURL, relativePath: relativePath)
        try verifyNoSymlinkChain(rootURL: rootURL, relativePath: relativePath)
        let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: target)
        var st = stat()
        if lstat(target.path, &st) == 0 {
            return (st.st_mode & S_IFMT) == S_IFREG
        }
        if lstat(placeholder.path, &st) == 0 {
            return (st.st_mode & S_IFMT) == S_IFREG
        }
        return false
    }

    static func readFile(
        rootURL: URL,
        relativePath: String,
        maxBytes: Int,
        driver: any CloudDriveUbiquitousDriver,
        timeoutSeconds: TimeInterval
    ) async throws -> CoffeeHubTransportReadOutcome {
        let target = try resolveSafeURL(rootURL: rootURL, relativePath: relativePath)
        try verifyNoSymlinkChain(rootURL: rootURL, relativePath: relativePath)

        let placeholder = CloudDrivePlaceholderCodec.placeholderURL(for: target)
        let hasRegular = CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: target)
        let hasPlaceholder = CloudDriveCoordinatedFS.regularFileExistsNoFollow(at: placeholder)
        if !hasRegular && !hasPlaceholder {
            return .missing
        }

        let materialized = try await ensureDownloaded(
            logicalURL: target,
            label: relativePath,
            driver: driver,
            timeoutSeconds: timeoutSeconds
        )
        guard materialized else {
            return .pendingDownload
        }

        return try coordinatedReadBytes(at: target, label: relativePath, maxBytes: maxBytes)
    }

    private static func ensureDownloaded(
        logicalURL: URL,
        label: String,
        driver: any CloudDriveUbiquitousDriver,
        timeoutSeconds: TimeInterval
    ) async throws -> Bool {
        try rejectSymlinkIfPresent(at: logicalURL, label: label)
        if driver.isDownloaded(at: logicalURL) {
            return true
        }
        do {
            try driver.startDownloading(at: logicalURL)
        } catch {
            if driver.isDownloaded(at: logicalURL) {
                return true
            }
        }
        let boundedTimeout = max(0.0, timeoutSeconds)
        let deadline = Date().addingTimeInterval(boundedTimeout)
        var sleepNs: UInt64 = 25_000_000
        while Date() < deadline {
            if driver.isDownloaded(at: logicalURL) {
                try rejectSymlinkIfPresent(at: logicalURL, label: label)
                return true
            }
            try? await Task.sleep(nanoseconds: sleepNs)
            sleepNs = min(sleepNs * 2, 250_000_000)
        }
        return driver.isDownloaded(at: logicalURL)
    }

    private static func coordinatedReadBytes(
        at target: URL,
        label: String,
        maxBytes: Int
    ) throws -> CoffeeHubTransportReadOutcome {
        var coordinatorError: NSError?
        var readError: Error?
        var payload: Data?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: target, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: target, label: label)
                try rejectSymlinkIfPresent(at: coordinatedURL, label: label)
                var checkURL = coordinatedURL
                checkURL.removeAllCachedResourceValues()
                let vals = try checkURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                if vals.isSymbolicLink == true {
                    throw CoffeeHubBridgeError.symlinkDetected(label)
                }
                guard vals.isRegularFile == true else {
                    throw CoffeeHubBridgeError.ioError("\(label) is not a regular file")
                }
                if let size = vals.fileSize, size > maxBytes {
                    throw CoffeeHubBridgeError.ioError("\(label) exceeds \(maxBytes) byte limit")
                }
                let data = try Data(contentsOf: coordinatedURL)
                guard data.count <= maxBytes else {
                    throw CoffeeHubBridgeError.ioError("\(label) exceeds \(maxBytes) byte limit")
                }
                payload = data
            } catch {
                let nsErr = error as NSError
                let isMissing = (nsErr.domain == NSCocoaErrorDomain
                    && (nsErr.code == NSFileReadNoSuchFileError || nsErr.code == NSFileNoSuchFileError))
                    || (nsErr.domain == NSPOSIXErrorDomain && Int32(nsErr.code) == ENOENT)
                if !isMissing {
                    readError = error
                }
            }
        }
        if let coordinatorError { throw CoffeeHubBridgeError.ioError(coordinatorError.localizedDescription) }
        if let readError {
            if let bridgeErr = readError as? CoffeeHubBridgeError { throw bridgeErr }
            throw CoffeeHubBridgeError.ioError(readError.localizedDescription)
        }
        guard let payload else { return .missing }
        return .data(payload)
    }

    static func writeFileAtomic(rootURL: URL, data: Data, relativePath: String) throws {
        let target = try resolveSafeURL(rootURL: rootURL, relativePath: relativePath)
        let parentRelPath = (relativePath as NSString).deletingLastPathComponent
        if !parentRelPath.isEmpty && parentRelPath != "." {
            try ensureDirectory(rootURL: rootURL, relativePath: parentRelPath)
        }
        try verifyNoSymlinkChain(rootURL: rootURL, relativePath: relativePath)
        var coordinatorError: NSError?
        var writeError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(writingItemAt: target, options: .forReplacing, error: &coordinatorError) { coordinatedURL in
            do {
                try rejectSymlinkIfPresent(at: target.deletingLastPathComponent(), label: parentRelPath)
                try rejectSymlinkIfPresent(at: target, label: relativePath)
                try rejectSymlinkIfPresent(at: coordinatedURL, label: relativePath)
                try data.write(to: coordinatedURL, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let coordinatorError { throw CoffeeHubBridgeError.ioError(coordinatorError.localizedDescription) }
        if let writeError {
            if let bridgeErr = writeError as? CoffeeHubBridgeError { throw bridgeErr }
            throw CoffeeHubBridgeError.ioError(writeError.localizedDescription)
        }
    }

    static func writeFileIfMissing(rootURL: URL, data: Data, relativePath: String) throws -> Bool {
        if try fileExistsOrPlaceholder(rootURL: rootURL, relativePath: relativePath) {
            return false
        }
        try writeFileAtomic(rootURL: rootURL, data: data, relativePath: relativePath)
        return true
    }
}

// MARK: - Production Native Private-Scope Ubiquity Transport

/// Coordinated transport over the paid private-scope Apple Ubiquity Container root
/// (`FileManager.default.url(forUbiquityContainerIdentifier:)`, strictly NEVER `Documents/`).
public final class NativeUbiquityContainerTransport: CoffeeHubContainerTransport, @unchecked Sendable {
    public let containerIdentifier: String
    public let rootURL: URL
    public let downloadTimeoutSeconds: TimeInterval
    private let driver: any CloudDriveUbiquitousDriver

    public var rootDescription: String {
        "ubiquity:\(containerIdentifier)"
    }

    public init(
        containerIdentifier: String,
        containerRootURL: URL,
        driver: any CloudDriveUbiquitousDriver = LiveCloudDriveUbiquitousDriver(),
        downloadTimeoutSeconds: TimeInterval = CoffeeHubSyncSpec.defaultDownloadTimeoutSeconds
    ) throws {
        let standardized = containerRootURL.standardizedFileURL
        guard NativeUbiquityContainerAccess.isHiddenPrivateScopeRoot(standardized) else {
            throw CoffeeHubBridgeError.unsafePath("Private Ubiquity root must never point inside Documents/")
        }
        self.containerIdentifier = containerIdentifier
        self.rootURL = standardized
        self.driver = driver
        self.downloadTimeoutSeconds = max(0.05, downloadTimeoutSeconds)
    }

    public convenience init?(
        explicitIdentifier: String? = nil,
        bundle: Bundle = .main,
        driver: any CloudDriveUbiquitousDriver = LiveCloudDriveUbiquitousDriver(),
        downloadTimeoutSeconds: TimeInterval = CoffeeHubSyncSpec.defaultDownloadTimeoutSeconds
    ) {
        let availability = NativeUbiquityContainerAccess.resolveAvailability(
            explicitIdentifier: explicitIdentifier,
            bundle: bundle
        )
        guard availability.isAvailable,
              let id = availability.configuredIdentifier,
              let root = availability.containerRootURL else {
            return nil
        }
        try? self.init(
            containerIdentifier: id,
            containerRootURL: root,
            driver: driver,
            downloadTimeoutSeconds: downloadTimeoutSeconds
        )
    }

    public func ensureDirectory(relativePath: String) async throws {
        try CoffeeHubCoordinatedTransportCore.ensureDirectory(rootURL: rootURL, relativePath: relativePath)
    }

    public func listEntries(in relativePath: String) async throws -> [CoffeeHubDirectoryEntry] {
        try CoffeeHubCoordinatedTransportCore.listEntries(rootURL: rootURL, relativePath: relativePath)
    }

    public func fileExistsOrPlaceholder(relativePath: String) async throws -> Bool {
        try CoffeeHubCoordinatedTransportCore.fileExistsOrPlaceholder(rootURL: rootURL, relativePath: relativePath)
    }

    public func readFile(relativePath: String, maxBytes: Int) async throws -> CoffeeHubTransportReadOutcome {
        try await CoffeeHubCoordinatedTransportCore.readFile(
            rootURL: rootURL,
            relativePath: relativePath,
            maxBytes: maxBytes,
            driver: driver,
            timeoutSeconds: downloadTimeoutSeconds
        )
    }

    public func writeFileAtomic(_ data: Data, relativePath: String) async throws {
        try CoffeeHubCoordinatedTransportCore.writeFileAtomic(
            rootURL: rootURL,
            data: data,
            relativePath: relativePath
        )
    }

    @discardableResult
    public func writeFileIfMissing(_ data: Data, relativePath: String) async throws -> Bool {
        try CoffeeHubCoordinatedTransportCore.writeFileIfMissing(
            rootURL: rootURL,
            data: data,
            relativePath: relativePath
        )
    }
}

// MARK: - Local Directory Loopback / Unit-Test Transport

/// Isomorphic local-filesystem transport mirroring `NativeUbiquityContainerTransport` for
/// deterministic SwiftPM unit tests, golden vector verification, and offline simulator loopback.
public final class LocalDirectoryCoffeeHubTransport: CoffeeHubContainerTransport, @unchecked Sendable {
    public let rootURL: URL
    public let downloadTimeoutSeconds: TimeInterval
    private let driver: any CloudDriveUbiquitousDriver

    public var rootDescription: String {
        "local:\(rootURL.lastPathComponent)"
    }

    public init(
        rootURL: URL,
        driver: any CloudDriveUbiquitousDriver = LiveCloudDriveUbiquitousDriver(),
        downloadTimeoutSeconds: TimeInterval = CoffeeHubSyncSpec.defaultDownloadTimeoutSeconds
    ) {
        self.rootURL = rootURL.standardizedFileURL
        self.driver = driver
        self.downloadTimeoutSeconds = max(0.05, downloadTimeoutSeconds)
    }

    public func ensureDirectory(relativePath: String) async throws {
        try CoffeeHubCoordinatedTransportCore.ensureDirectory(rootURL: rootURL, relativePath: relativePath)
    }

    public func listEntries(in relativePath: String) async throws -> [CoffeeHubDirectoryEntry] {
        try CoffeeHubCoordinatedTransportCore.listEntries(rootURL: rootURL, relativePath: relativePath)
    }

    public func fileExistsOrPlaceholder(relativePath: String) async throws -> Bool {
        try CoffeeHubCoordinatedTransportCore.fileExistsOrPlaceholder(rootURL: rootURL, relativePath: relativePath)
    }

    public func readFile(relativePath: String, maxBytes: Int) async throws -> CoffeeHubTransportReadOutcome {
        try await CoffeeHubCoordinatedTransportCore.readFile(
            rootURL: rootURL,
            relativePath: relativePath,
            maxBytes: maxBytes,
            driver: driver,
            timeoutSeconds: downloadTimeoutSeconds
        )
    }

    public func writeFileAtomic(_ data: Data, relativePath: String) async throws {
        try CoffeeHubCoordinatedTransportCore.writeFileAtomic(
            rootURL: rootURL,
            data: data,
            relativePath: relativePath
        )
    }

    @discardableResult
    public func writeFileIfMissing(_ data: Data, relativePath: String) async throws -> Bool {
        try CoffeeHubCoordinatedTransportCore.writeFileIfMissing(
            rootURL: rootURL,
            data: data,
            relativePath: relativePath
        )
    }
}

// MARK: - Generation-Guarded NSMetadataQueryUbiquitousDataScope Observer

/// Observes remote changes inside the hidden private Ubiquity Data Scope strictly using
/// `[NSMetadataQueryUbiquitousDataScope]`. Uses a monotonic generation guard so stopping the
/// observer immediately suppresses any in-flight or late notifications.
public final class NativeUbiquityMetadataObserver: @unchecked Sendable {
    public let searchScopes: [String] = [NSMetadataQueryUbiquitousDataScope]

    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var isRunning: Bool = false
    private var query: NSMetadataQuery?
    private var observerTokens: [NSObjectProtocol] = []
    private var onRemoteChange: (@Sendable () -> Void)?

    public init() {}

    deinit {
        stop()
    }

    public var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    public var active: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning
    }

    /// Starts observing `NSMetadataQueryUbiquitousDataScope` on the main RunLoop.
    @discardableResult
    public func start(onRemoteChange: @escaping @Sendable () -> Void) -> UInt64 {
        lock.lock()
        generation &+= 1
        let activeGen = generation
        isRunning = true
        self.onRemoteChange = onRemoteChange
        let oldQuery = query
        let oldTokens = observerTokens
        query = nil
        observerTokens = []
        lock.unlock()

        let scopes = searchScopes
        DispatchQueue.main.async { [weak self] in
            if let oldQuery {
                oldQuery.disableUpdates()
                oldQuery.stop()
            }
            for token in oldTokens {
                NotificationCenter.default.removeObserver(token)
            }
            guard let self, self.isGenerationCurrent(activeGen) else { return }

            let newQuery = NSMetadataQuery()
            newQuery.searchScopes = scopes
            newQuery.predicate = NSPredicate(format: "%K LIKE '*'", NSMetadataItemFSNameKey)

            let finishToken = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: newQuery,
                queue: .main
            ) { [weak self] _ in
                self?.deliverChangeIfCurrent(generation: activeGen)
            }
            let updateToken = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidUpdate,
                object: newQuery,
                queue: .main
            ) { [weak self] _ in
                self?.deliverChangeIfCurrent(generation: activeGen)
            }

            self.lock.lock()
            let stillCurrent = (self.generation == activeGen && self.isRunning)
            if stillCurrent {
                self.query = newQuery
                self.observerTokens = [finishToken, updateToken]
            }
            self.lock.unlock()

            if stillCurrent {
                _ = newQuery.start()
            } else {
                NotificationCenter.default.removeObserver(finishToken)
                NotificationCenter.default.removeObserver(updateToken)
            }
        }
        return activeGen
    }

    /// Immediately increments the generation guard and stops the underlying `NSMetadataQuery`.
    public func stop() {
        lock.lock()
        generation &+= 1
        isRunning = false
        onRemoteChange = nil
        let oldQuery = query
        let oldTokens = observerTokens
        query = nil
        observerTokens = []
        lock.unlock()

        if oldQuery != nil || !oldTokens.isEmpty {
            DispatchQueue.main.async {
                if let oldQuery {
                    oldQuery.disableUpdates()
                    oldQuery.stop()
                }
                for token in oldTokens {
                    NotificationCenter.default.removeObserver(token)
                }
            }
        }
    }

    internal func isGenerationCurrent(_ gen: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return isRunning && generation == gen
    }

    @discardableResult
    internal func deliverChangeIfCurrent(generation gen: UInt64) -> Bool {
        lock.lock()
        let handler: (@Sendable () -> Void)? = (isRunning && generation == gen) ? onRemoteChange : nil
        lock.unlock()
        guard let handler else { return false }
        handler()
        return true
    }
}
