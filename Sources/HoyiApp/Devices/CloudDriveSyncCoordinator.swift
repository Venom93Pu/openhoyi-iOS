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
        case succeeded(
            summary: CloudDriveSyncSummary,
            label: String?,
            refreshedBookmark: Data?,
            coffeeHubOutcome: CoffeeHubSyncOutcome?
        )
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
                refreshedBookmark: refreshedBookmark,
                coffeeHubOutcome: nil
            )
        } catch CloudDriveSyncError.extractionActive {
            return .pausedBrewing
        } catch {
            let message = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            return CloudDriveFolderAccess.isPermissionError(error) ? .permissionLost(message) : .failed(message)
        }
    }

    static func runNativePrivateUbiquitySynchronize(
        availability: NativeUbiquityContainerAvailability,
        sandbox: StorageSandbox,
        deviceId: String,
        syncAppearanceAndWallpaper: Bool,
        aiBridge: (any CloudDriveAiSyncBridge)?,
        coffeeHubAiBridge: (any CoffeeHubAiProfileSyncBridge)?,
        unsettledShotIds: Set<String>,
        isExtractionActive: @escaping @Sendable () -> Bool
    ) async -> SyncOutcome {
        guard availability.isAvailable,
              let containerId = availability.configuredIdentifier,
              let containerRoot = availability.containerRootURL,
              let openHoyiV1Root = availability.openHoyiV1RootURL else {
            return .failed("Native iCloud container unavailable")
        }

        do {
            let transport = try NativeUbiquityContainerTransport(
                containerIdentifier: containerId,
                containerRootURL: containerRoot
            )
            let coffeeHubDeviceId = CoffeeHubSyncDeviceId.normalized(from: deviceId)
            let coffeeHubEngine = CoffeeHubBridgeEngine(
                sandbox: sandbox,
                deviceId: coffeeHubDeviceId,
                transport: transport,
                aiProfileBridge: coffeeHubAiBridge
            )
            let coffeeHubOutcome = try await coffeeHubEngine.synchronize(
                isShotActiveOrUnsettled: isExtractionActive,
                unsettledShotIds: unsettledShotIds
            )

            try await transport.ensureDirectory(relativePath: CoffeeHubSyncSpec.openHoyiContainerSubpath)

            let cloudEngine = CloudDriveSyncEngine(
                sandbox: sandbox,
                deviceId: deviceId,
                aiBridge: aiBridge
            )
            let openHoyiSummary = try await cloudEngine.synchronize(
                syncRootURL: openHoyiV1Root,
                syncAppearanceAndWallpaper: syncAppearanceAndWallpaper,
                isExtractionActive: isExtractionActive,
                transportMode: .nativePrivateUbiquity,
                externalShotTombstones: coffeeHubOutcome.deletedBrewTombstones
            )

            let combined = CloudDriveSyncSummary(
                shotsUploaded: openHoyiSummary.shotsUploaded + coffeeHubOutcome.brewsPublished,
                shotsDownloaded: openHoyiSummary.shotsDownloaded,
                shotsDeleted: openHoyiSummary.shotsDeleted,
                curvesMerged: openHoyiSummary.curvesMerged,
                sequencesMerged: openHoyiSummary.sequencesMerged,
                journalMerged: max(openHoyiSummary.journalMerged, coffeeHubOutcome.overlaysMerged),
                shotReviewsMerged: openHoyiSummary.shotReviewsMerged,
                beanEventsMerged: max(openHoyiSummary.beanEventsMerged, coffeeHubOutcome.ledgerEventsMerged),
                beanMetadataMerged: max(openHoyiSummary.beanMetadataMerged, coffeeHubOutcome.lotsMerged),
                preferenceGroupsMerged: openHoyiSummary.preferenceGroupsMerged,
                wallpaperSynced: openHoyiSummary.wallpaperSynced,
                aiSessionsMerged: openHoyiSummary.aiSessionsMerged,
                aiProfilesMerged: max(openHoyiSummary.aiProfilesMerged, coffeeHubOutcome.aiProfilesMerged),
                aiReportsMerged: openHoyiSummary.aiReportsMerged,
                peerDeviceCount: max(openHoyiSummary.peerDeviceCount, coffeeHubOutcome.peerDeviceCount),
                pendingCloudDownloads: openHoyiSummary.pendingCloudDownloads + coffeeHubOutcome.pendingCloudDownloads,
                localChangesApplied: openHoyiSummary.localChangesApplied
                    || coffeeHubOutcome.localChangesApplied
                    || !coffeeHubOutcome.remoteAiProfileChanges.isEmpty,
                syncedAtMs: max(openHoyiSummary.syncedAtMs, coffeeHubOutcome.syncedAtMs)
            )
            return .succeeded(
                summary: combined,
                label: nil,
                refreshedBookmark: nil,
                coffeeHubOutcome: coffeeHubOutcome
            )
        } catch CoffeeHubBridgeError.shotActiveOrUnsettled {
            return .pausedBrewing
        } catch CloudDriveSyncError.extractionActive {
            return .pausedBrewing
        } catch CoffeeHubBridgeError.manifestEvictedPendingDownload {
            return .failed("iCloud CoffeeHub manifest is downloading")
        } catch {
            let message = CloudDriveFolderAccess.nonSensitiveErrorCodeSummary(for: error)
            return .failed(message)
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
    private(set) var nativeContainerAvailability: NativeUbiquityContainerAvailability
    private(set) var isSyncing: Bool = false
    private(set) var lastRunResult: CloudDriveSyncRunResult?
    private(set) var lastCoffeeHubOutcome: CoffeeHubSyncOutcome?
    private(set) var hasPendingDeferredSync: Bool = false
    private(set) var activeTriggerReason: String?

    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private let metadataObserver = NativeUbiquityMetadataObserver()

    var folderDisplayName: String? {
        settings.folderLabel
    }

    var isNativePrivateUbiquityAvailable: Bool {
        nativeContainerAvailability.isAvailable
    }

    /// Resolves the effective runtime sync transport mode, always falling back safely to
    /// `.folderBookmark` when the current build lacks a valid paid native Ubiquity container.
    var effectiveTransportMode: CloudSyncTransportMode {
        if settings.transportMode == .nativePrivateUbiquity && nativeContainerAvailability.isAvailable {
            return .nativePrivateUbiquity
        }
        return .folderBookmark
    }

    var hasAuthorizedFolder: Bool {
        guard let data = userDefaults.data(forKey: bookmarkKey), !data.isEmpty else { return false }
        return settings.lastOutcome != .permissionLost
    }

    /// True whenever the currently selected sync transport has a usable target (either a live
    /// paid native Ubiquity container or an authorized zero-entitlement iCloud Drive folder).
    var hasReadySyncTarget: Bool {
        switch effectiveTransportMode {
        case .nativePrivateUbiquity:
            return nativeContainerAvailability.isAvailable
        case .folderBookmark:
            return hasAuthorizedFolder
        }
    }

    var isPermissionLost: Bool {
        effectiveTransportMode == .folderBookmark && settings.lastOutcome == .permissionLost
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
        self.nativeContainerAvailability = NativeUbiquityContainerAccess.resolveAvailability()

        if let data = userDefaults.data(forKey: settingsKey),
           let decoded = try? JSONDecoder().decode(CloudDriveSyncSettings.self, from: data) {
            self.settings = decoded
        } else {
            let initial = CloudDriveSyncSettings()
            self.settings = initial
            persistSettings()
        }
    }

    @discardableResult
    func refreshNativeContainerAvailability() -> NativeUbiquityContainerAvailability {
        let resolved = NativeUbiquityContainerAccess.resolveAvailability()
        nativeContainerAvailability = resolved
        return resolved
    }

    func setTransportMode(_ mode: CloudSyncTransportMode) {
        let resolvedMode: CloudSyncTransportMode = (mode == .nativePrivateUbiquity && nativeContainerAvailability.isAvailable)
            ? .nativePrivateUbiquity
            : .folderBookmark
        guard settings.transportMode != resolvedMode else { return }
        cancelDebouncedSync()
        if resolvedMode != .nativePrivateUbiquity {
            stopNativeMetadataObservation()
        } else if settings.lastOutcome == .permissionLost {
            settings.lastOutcome = .none
            settings.lastError = nil
        }
        settings.transportMode = resolvedMode
        persistSettings()
    }

    func startNativeMetadataObservationIfNeeded(
        runtimeMode: AppRuntimeMode,
        onRemoteChange: @escaping @MainActor () -> Void
    ) {
        guard runtimeMode == .live,
              settings.enabled,
              effectiveTransportMode == .nativePrivateUbiquity else {
            metadataObserver.stop()
            return
        }
        guard !metadataObserver.active else { return }
        _ = metadataObserver.start {
            Task { @MainActor in
                onRemoteChange()
            }
        }
    }

    func stopNativeMetadataObservation() {
        metadataObserver.stop()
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
            stopNativeMetadataObservation()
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
        let availability = refreshNativeContainerAvailability()
        if effectiveTransportMode == .nativePrivateUbiquity {
            return availability.isAvailable
        }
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
        guard settings.enabled, hasReadySyncTarget else { return }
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
        coffeeHubAiBridge: (any CoffeeHubAiProfileSyncBridge)? = nil,
        unsettledShotIds: Set<String> = [],
        reason: String
    ) async -> CloudDriveSyncRunResult {
        // Hard isolation: strictly refuse Mock sandbox.
        guard runtimeMode == .live && sandbox.mode == .live else {
            cancelDebouncedSync()
            stopNativeMetadataObservation()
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

        let activeMode = effectiveTransportMode
        let currentAvailability = nativeContainerAvailability
        let bookmark: Data?

        if activeMode == .nativePrivateUbiquity {
            guard currentAvailability.isAvailable else {
                lastRunResult = .skippedNoFolder
                return .skippedNoFolder
            }
            bookmark = nil
        } else {
            if settings.lastOutcome == .permissionLost {
                let msg = settings.lastError ?? "Sync folder permission lost"
                let res = CloudDriveSyncRunResult.permissionLost(msg)
                lastRunResult = res
                return res
            }

            guard let storedBookmark = userDefaults.data(forKey: bookmarkKey), !storedBookmark.isEmpty else {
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
            bookmark = storedBookmark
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

        let outcome: CloudDriveFolderIO.SyncOutcome
        if activeMode == .nativePrivateUbiquity {
            outcome = await Task.detached(priority: .utility) {
                await CloudDriveFolderIO.runNativePrivateUbiquitySynchronize(
                    availability: currentAvailability,
                    sandbox: sandbox,
                    deviceId: deviceId,
                    syncAppearanceAndWallpaper: syncAppearance,
                    aiBridge: aiBridge,
                    coffeeHubAiBridge: coffeeHubAiBridge,
                    unsettledShotIds: unsettledShotIds,
                    isExtractionActive: isExtractionActiveOrBusy
                )
            }.value
        } else if let bookmark {
            outcome = await Task.detached(priority: .utility) {
                await CloudDriveFolderIO.runSynchronize(
                    bookmarkData: bookmark,
                    sandbox: sandbox,
                    deviceId: deviceId,
                    syncAppearanceAndWallpaper: syncAppearance,
                    aiBridge: aiBridge,
                    isExtractionActive: isExtractionActiveOrBusy
                )
            }.value
        } else {
            lastRunResult = .skippedNoFolder
            return .skippedNoFolder
        }

        switch outcome {
        case .succeeded(let summary, let label, let refreshedBookmark, let coffeeHubOutcome):
            if let refreshedBookmark {
                userDefaults.set(refreshedBookmark, forKey: bookmarkKey)
            }
            if let label, settings.folderLabel != label {
                settings.folderLabel = label
            }
            lastCoffeeHubOutcome = coffeeHubOutcome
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
