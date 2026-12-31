import Foundation
import HoyiAI
import HoyiData
import Observation

enum CloudDriveSyncRunResult: Equatable, Sendable {
    case pausedMock
    case pausedBrewing
    case skippedDisabled
    case skippedNoFolder
    case skippedBusy
    case permissionLost(String)
    case succeeded(CloudDriveSyncSummary)
    case failed(String)
}

/// Off-main-actor bookmark resolution, symlink/permission probe, and `CloudDriveSyncEngine` invocation.
private enum CloudDriveFolderIO {
    enum ProbeOutcome: Sendable {
        case accessible(label: String?, refreshedBookmark: Data?)
        case permissionLost(String)
        case transientFailure(String)
    }

    enum SyncOutcome: Sendable {
        case succeeded(summary: CloudDriveSyncSummary, label: String?, refreshedBookmark: Data?)
        case pausedBrewing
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
            try CloudDriveFolderAccess.probeFolderReadWrite(at: resolved.url)
            var refreshedBookmark: Data?
            if resolved.isStale {
                refreshedBookmark = try? CloudDriveFolderAccess.createBookmark(for: resolved.url)
            }
            let label = resolved.url.lastPathComponent.isEmpty ? nil : resolved.url.lastPathComponent
            return .accessible(label: label, refreshedBookmark: refreshedBookmark)
        } catch {
            let message = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            return CloudDriveFolderAccess.isPermissionError(error) ? .permissionLost(message) : .transientFailure(message)
        }
    }

    static func runSynchronize(
        bookmarkData: Data,
        sandbox: StorageSandbox,
        deviceId: String,
        syncAppearanceAndWallpaper: Bool,
        aiBridge: (any CloudDriveAiSyncBridge)?,
        isExtractionActive: @escaping @Sendable () -> Bool
    ) async -> SyncOutcome {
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
            refreshedBookmark = try? CloudDriveFolderAccess.createBookmark(for: resolved.url)
        }

        do {
            try CloudDriveFolderAccess.probeFolderReadWrite(at: resolved.url)
        } catch {
            let message = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            return CloudDriveFolderAccess.isPermissionError(error) ? .permissionLost(message) : .failed(message)
        }

        let engine = CloudDriveSyncEngine(
            sandbox: sandbox,
            deviceId: deviceId,
            aiBridge: aiBridge
        )
        do {
            let summary = try await engine.synchronize(
                syncRootURL: resolved.url,
                syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
                isExtractionActive: isExtractionActive
            )
            let label = resolved.url.lastPathComponent.isEmpty ? nil : resolved.url.lastPathComponent
            return .succeeded(
                summary: summary,
                label: label,
                refreshedBookmark: refreshedBookmark
            )
        } catch CloudDriveSyncError.extractionActive {
            return .pausedBrewing
        } catch {
            let message = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            return CloudDriveFolderAccess.isPermissionError(error) ? .permissionLost(message) : .failed(message)
        }
    }

    static func resolveBookmark(_ data: Data) throws -> (url: URL, isStale: Bool) {
        try CloudDriveFolderAccess.resolveBookmark(data)
    }
}

/// `@MainActor` coordinator managing zero-entitlement iCloud Drive folder sync:
/// - Reuses Security-Scoped Bookmarks (strictly in device-local `UserDefaults`, never in sync files).
/// - Auto-refreshes stale bookmarks and surfaces persistent recovery prompts on permission loss.
/// - Triggers automatically on launch, foreground return, post-shot settlement, and 4s debounced local edits.
/// - Strictly pauses during active/unsettled extractions (`isShotActiveOrUnsettled`) and in `.mock` sandbox.
@MainActor
@Observable
final class CloudDriveSyncCoordinator {
    static let localChangeDebounceNanoseconds: UInt64 = 4_000_000_000 // 4 seconds

    private let userDefaults: UserDefaults
    private let bookmarkKey: String
    private let settingsKey: String

    private(set) var settings: CloudDriveSyncSettings
    private(set) var isSyncing: Bool = false
    private(set) var lastRunResult: CloudDriveSyncRunResult?
    private(set) var hasPendingDeferredSync: Bool = false
    private(set) var activeTriggerReason: String?

    @ObservationIgnored private var debounceTask: Task<Void, Never>?

    var folderDisplayName: String? {
        settings.folderLabel
    }

    var hasAuthorizedFolder: Bool {
        guard let data = userDefaults.data(forKey: bookmarkKey), !data.isEmpty else { return false }
        return settings.lastOutcome != .permissionLost
    }

    var isPermissionLost: Bool {
        settings.lastOutcome == .permissionLost
    }

    var shortDeviceId: String {
        let raw = settings.deviceId
        if raw.hasPrefix("dev-") {
            return String(raw.dropFirst(4).prefix(8))
        }
        return String(raw.prefix(8))
    }

    init(
        userDefaults: UserDefaults = .standard,
        namespace: String = "live"
    ) {
        self.userDefaults = userDefaults
        self.bookmarkKey = "openhoyi.clouddrive.folderBookmark.\(namespace)"
        self.settingsKey = "openhoyi.clouddrive.settings.\(namespace)"

        if let data = userDefaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(CloudDriveSyncSettings.self, from: data) {
            self.settings = decoded
        } else {
            let initial = CloudDriveSyncSettings()
            self.settings = initial
            persistSettings()
        }
    }

    // MARK: - Folder Authorization & Settings

    @discardableResult
    func selectFolder(
        url: URL,
        alreadyAccessingSecurityScope: Bool = false
    ) async throws -> String {
        let hadExistingFolder = (userDefaults.data(forKey: bookmarkKey)?.isEmpty == false)
            && settings.folderLabel != nil
        let authorized = try await CloudDriveFolderAccess.authorizeFolderAsync(
            url: url,
            alreadyAccessingSecurityScope: alreadyAccessingSecurityScope
        )

        userDefaults.set(authorized.bookmarkData, forKey: bookmarkKey)
        settings.markAuthorized(folderLabel: authorized.displayName)
        if !hadExistingFolder {
            settings.enabled = true
        }
        persistSettings()
        return authorized.displayName
    }

    func clearFolder() {
        cancelDebouncedSync()
        userDefaults.removeObject(forKey: bookmarkKey)
        settings.folderLabel = nil
        settings.enabled = false
        if settings.lastOutcome == .permissionLost {
            settings.lastOutcome = .none
        }
        settings.lastError = nil
        persistSettings()
        lastRunResult = nil
        hasPendingDeferredSync = false
    }

    func setEnabled(_ enabled: Bool) {
        if !enabled {
            cancelDebouncedSync()
            hasPendingDeferredSync = false
        }
        settings.enabled = enabled
        persistSettings()
    }

    func setSyncAppearanceAndWallpaper(_ enabled: Bool) {
        settings.syncAppearanceAndWallpaper = enabled
        persistSettings()
    }

    func refreshAccessStatus() async -> Bool {
        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if settings.folderLabel != nil || settings.enabled {
                settings.markPermissionLost(error: "Sync folder bookmark missing")
                persistSettings()
            }
            return false
        }

        let outcome = await Task.detached(priority: .utility) {
            CloudDriveFolderIO.resolveAndProbe(bookmarkData: bookmark)
        }.value

        switch outcome {
        case .accessible(let label, let refreshedBookmark):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
            }
            let effectiveLabel = label ?? settings.folderLabel
            if settings.lastOutcome == .permissionLost || settings.folderLabel != effectiveLabel {
                settings.markAuthorized(folderLabel: effectiveLabel)
                persistSettings()
            }
            return true
        case .permissionLost(let message):
            settings.markPermissionLost(error: message)
            persistSettings()
            return false
        case .transientFailure(let message):
            if settings.lastOutcome != .permissionLost {
                settings.recordFailure(error: message)
                persistSettings()
            }
            return false
        }
    }

    // MARK: - Debounce & Trigger Scheduling

    func cancelDebouncedSync() {
        debounceTask?.cancel()
        debounceTask = nil
    }

    func scheduleDebouncedSync(
        reason: String,
        action: @escaping @MainActor () async -> Void
    ) {
        guard settings.enabled, hasAuthorizedFolder else { return }
        debounceTask?.cancel()
        debounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.localChangeDebounceNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.debounceTask = nil
            await action()
        }
        activeTriggerReason = reason
    }

    func markDeferredSyncNeeded() {
        hasPendingDeferredSync = true
    }

    func clearDeferredSyncFlag() {
        hasPendingDeferredSync = false
    }

    // MARK: - Sync Execution

    func runSync(
        runtimeMode: AppRuntimeMode,
        sandbox: StorageSandbox,
        isManual: Bool,
        isExtractionActiveOrBusy: @escaping @Sendable () -> Bool,
        aiBridge: (any CloudDriveAiSyncBridge)?,
        reason: String
    ) async -> CloudDriveSyncRunResult {
        // Hard isolation: strictly refuse Mock sandbox.
        guard runtimeMode == .live && sandbox.mode == .live else {
            cancelDebouncedSync()
            hasPendingDeferredSync = false
            lastRunResult = .pausedMock
            return .pausedMock
        }

        if !isManual && !settings.enabled {
            lastRunResult = .skippedDisabled
            return .skippedDisabled
        }

        guard !isSyncing else {
            if !isManual {
                hasPendingDeferredSync = true
            }
            return .skippedBusy
        }

        // Strictly pause during active or unsettled extractions.
        if isExtractionActiveOrBusy() {
            hasPendingDeferredSync = true
            lastRunResult = .pausedBrewing
            return .pausedBrewing
        }

        if settings.lastOutcome == .permissionLost {
            let msg = settings.lastError ?? "Sync folder permission lost"
            let res = CloudDriveSyncRunResult.permissionLost(msg)
            lastRunResult = res
            return res
        }

        guard let bookmark = userDefaults.data(forKey: bookmarkKey), !bookmark.isEmpty else {
            if settings.folderLabel != nil || settings.enabled {
                let msg = "Sync folder bookmark missing"
                settings.markPermissionLost(error: msg)
                persistSettings()
                let res = CloudDriveSyncRunResult.permissionLost(msg)
                lastRunResult = res
                return res
            }
            lastRunResult = .skippedNoFolder
            return .skippedNoFolder
        }

        isSyncing = true
        activeTriggerReason = reason
        hasPendingDeferredSync = false
        defer {
            isSyncing = false
            activeTriggerReason = nil
        }

        let deviceId = settings.deviceId
        let syncAppearance = settings.syncAppearanceAndWallpaper

        let outcome = await Task.detached(priority: .utility) {
            await CloudDriveFolderIO.runSynchronize(
                bookmarkData: bookmark,
                sandbox: sandbox,
                deviceId: deviceId,
                syncAppearanceAndWallpaper: syncAppearance,
                aiBridge: aiBridge,
                isExtractionActive: isExtractionActiveOrBusy
            )
        }.value

        switch outcome {
        case .succeeded(let summary, let label, let refreshedBookmark):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
            }
            if let label, settings.folderLabel != label {
                settings.folderLabel = label
            }
            settings.recordSuccess(summary: summary)
            persistSettings()
            let res = CloudDriveSyncRunResult.succeeded(summary)
            lastRunResult = res
            return res

        case .pausedBrewing:
            hasPendingDeferredSync = true
            lastRunResult = .pausedBrewing
            return .pausedBrewing

        case .permissionLost(let message):
            settings.markPermissionLost(error: message)
            persistSettings()
            let res = CloudDriveSyncRunResult.permissionLost(message)
            lastRunResult = res
            return res

        case .failed(let message):
            settings.recordFailure(error: message)
            persistSettings()
            let res = CloudDriveSyncRunResult.failed(message)
            lastRunResult = res
            return res
        }
    }

    // MARK: - Persistence

    private func persistSettings() {
        if let encoded = try? JSONEncoder().encode(settings) {
            userDefaults.set(encoded, forKey: settingsKey)
        }
    }
}
