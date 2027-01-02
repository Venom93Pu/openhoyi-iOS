import Foundation
import HoyiAI
import HoyiData
import Observation

// MARK: - AppShellStore iCloud Drive Zero-Entitlement Incremental Sync Integration

extension AppShellStore {
    /// True whenever hardware extraction, manual lever, unknown-outcome recovery, or ZIP backup
    /// is active so sync strictly pauses and never races with hardware writes or backup restores.
    var isDeviceBusyForCloudDriveSync: Bool {
        isShotActiveOrUnsettled
            || isNavigationLocked
            || isStartingOrStopping
            || manualShotActive
            || rightLeverAutoActive
            || isBackupOperationInFlight
            || isSwitchingMode
    }

    // MARK: - Lifecycle Hooks

    func bootstrapCloudDriveSync() async {
        guard isBootstrapped else { return }
        startCloudDriveLocalChangeObservation()
        guard runtimeMode == .live else {
            cloudDriveSyncCoordinator.cancelDebouncedSync()
            cloudDriveSyncCoordinator.stopNativeMetadataObservation()
            return
        }
        guard cloudDriveSyncCoordinator.settings.enabled else {
            cloudDriveSyncCoordinator.stopNativeMetadataObservation()
            return
        }
        let accessible = await cloudDriveSyncCoordinator.refreshAccessStatus()
        guard accessible, runtimeMode == .live else { return }
        armNativeUbiquityMetadataObserverIfNeeded()
        _ = await performCloudDriveSync(isManual: false, reason: "app_launch")
    }

    func handleCloudDriveSyncForegroundChange(isActive: Bool) {
        if !isActive {
            cloudDriveSyncCoordinator.cancelDebouncedSync()
            cloudDriveSyncCoordinator.stopNativeMetadataObservation()
            return
        }
        guard isBootstrapped,
              runtimeMode == .live,
              cloudDriveSyncCoordinator.settings.enabled else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let accessible = await self.cloudDriveSyncCoordinator.refreshAccessStatus()
            guard accessible, self.runtimeMode == .live else { return }
            self.armNativeUbiquityMetadataObserverIfNeeded()
            _ = await self.performCloudDriveSync(isManual: false, reason: "foreground_active")
        }
    }

    func handleCloudDriveSyncRuntimeModeChanged() {
        cloudDriveSyncCoordinator.cancelDebouncedSync()
        cloudDriveSyncCoordinator.stopNativeMetadataObservation()
        if runtimeMode == .live {
            startCloudDriveLocalChangeObservation()
            if isBootstrapped && cloudDriveSyncCoordinator.settings.enabled && cloudDriveSyncCoordinator.hasReadySyncTarget {
                armNativeUbiquityMetadataObserverIfNeeded()
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.performCloudDriveSync(isManual: false, reason: "switched_to_live")
                }
            }
        }
    }

    func notifyCloudDriveShotSettled() {
        notifyLanFullSyncShotSettled()
        guard isBootstrapped,
              runtimeMode == .live,
              cloudDriveSyncCoordinator.settings.enabled,
              cloudDriveSyncCoordinator.hasReadySyncTarget else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performCloudDriveSync(isManual: false, reason: "shot_settled")
        }
    }

    func notifyCloudDriveLocalChange(reason: String) {
        notifyLanFullSyncLocalChange(reason: reason)
        guard isBootstrapped,
              runtimeMode == .live,
              !isSwitchingMode,
              !isBackupOperationInFlight,
              !isApplyingCloudDriveSyncReload,
              cloudDriveSyncCoordinator.settings.enabled,
              cloudDriveSyncCoordinator.hasReadySyncTarget else {
            return
        }
        if isDeviceBusyForCloudDriveSync {
            cloudDriveSyncCoordinator.markDeferredSyncNeeded()
            return
        }
        cloudDriveSyncCoordinator.scheduleDebouncedSync(reason: reason) { [weak self] in
            guard let self else { return }
            _ = await self.performCloudDriveSync(isManual: false, reason: "debounced:\(reason)")
        }
    }

    private func armNativeUbiquityMetadataObserverIfNeeded() {
        cloudDriveSyncCoordinator.startNativeMetadataObservationIfNeeded(runtimeMode: runtimeMode) { [weak self] in
            guard let self else { return }
            guard self.runtimeMode == .live,
                  self.cloudDriveSyncCoordinator.settings.enabled,
                  self.cloudDriveSyncCoordinator.effectiveTransportMode == .nativePrivateUbiquity else {
                return
            }
            if self.isDeviceBusyForCloudDriveSync {
                self.cloudDriveSyncCoordinator.markDeferredSyncNeeded()
                return
            }
            self.cloudDriveSyncCoordinator.scheduleDebouncedSync(reason: "ubiquity_metadata_update") { [weak self] in
                guard let self else { return }
                _ = await self.performCloudDriveSync(isManual: false, reason: "ubiquity_metadata_update")
            }
        }
    }

    // MARK: - User Actions from Settings UI

    @discardableResult
    func selectCloudDriveSyncFolder(
        url: URL,
        alreadyAccessingSecurityScope: Bool = false
    ) async throws -> String {
        let label = try await cloudDriveSyncCoordinator.selectFolder(
            url: url,
            alreadyAccessingSecurityScope: alreadyAccessingSecurityScope
        )
        if runtimeMode == .live && cloudDriveSyncCoordinator.settings.enabled {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performCloudDriveSync(isManual: false, reason: "folder_selected")
            }
        }
        return label
    }

    /// Records a closed-set, path-free diagnostic event for folder picker flows
    /// (`icloud_sync` and `auto_backup`). Strictly excludes local paths, folder names, and bookmarks.
    func recordFolderPickDiagnostic(
        target: String,
        outcome: String,
        source: String = "picker",
        detail: String? = nil,
        errorCode: String? = nil,
        securityScopeAccessed: Bool? = nil
    ) {
        var fields: [String: String] = [
            "target": target,
            "source": source,
            "outcome": outcome,
        ]
        if let detail, !detail.isEmpty {
            fields["detail"] = detail
        }
        if let errorCode, !errorCode.isEmpty {
            fields["errorCode"] = errorCode
        }
        if let securityScopeAccessed {
            fields["scopeAccessed"] = securityScopeAccessed ? "true" : "false"
        }
        traceStore?.record(kind: "cloud_sync.folder_pick", fields: fields)
    }

    func clearCloudDriveSyncFolder() {
        cloudDriveSyncCoordinator.clearFolder()
    }

    func setCloudDriveTransportMode(_ mode: CloudSyncTransportMode) {
        cloudDriveSyncCoordinator.setTransportMode(mode)
        armNativeUbiquityMetadataObserverIfNeeded()
        if runtimeMode == .live
            && cloudDriveSyncCoordinator.settings.enabled
            && cloudDriveSyncCoordinator.hasReadySyncTarget {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performCloudDriveSync(isManual: false, reason: "transport_mode_changed")
            }
        }
    }

    func setCloudDriveSyncEnabled(_ enabled: Bool) {
        cloudDriveSyncCoordinator.setEnabled(enabled)
        armNativeUbiquityMetadataObserverIfNeeded()
        if enabled && runtimeMode == .live && cloudDriveSyncCoordinator.hasReadySyncTarget {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performCloudDriveSync(isManual: false, reason: "sync_enabled")
            }
        }
    }

    func setCloudDriveSyncAppearanceAndWallpaper(_ enabled: Bool) {
        cloudDriveSyncCoordinator.setSyncAppearanceAndWallpaper(enabled)
        notifyCloudDriveLocalChange(reason: "appearance_sync_toggled")
    }

    @discardableResult
    func runCloudDriveSyncNow() async -> CloudDriveSyncRunResult {
        await performCloudDriveSync(isManual: true, reason: "manual_now")
    }

    // MARK: - Core Execution & Safe Store Reload

    @discardableResult
    private func performCloudDriveSync(isManual: Bool, reason: String) async -> CloudDriveSyncRunResult {
        guard runtimeMode == .live, sandbox.mode == .live else {
            return .pausedMock
        }
        guard !isDeviceBusyForCloudDriveSync else {
            cloudDriveSyncCoordinator.markDeferredSyncNeeded()
            return .pausedBrewing
        }

        let targetSandbox = sandbox
        let aiBridge = makePortableAiSyncBridgeIfAvailable(for: targetSandbox)
        let coffeeHubAiBridge = makeCoffeeHubAiProfileBridgeIfAvailable(for: targetSandbox)
        var unsettledIds = Set<String>()
        if let activeId = activeShotId, isShotActiveOrUnsettled {
            unsettledIds.insert(activeId)
        }
        if let dripId = pendingPostStopDripShot?.shotId {
            unsettledIds.insert(dripId)
        }

        // Thread-safe atomic flag updated on MainActor so off-actor engine reads real extraction status cleanly.
        let busyFlag = CloudDriveBusyFlagBox(initial: isDeviceBusyForCloudDriveSync)
        let busyWatcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                busyFlag.set(self.isDeviceBusyForCloudDriveSync || self.runtimeMode != .live)
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { busyWatcher.cancel() }

        let result = await cloudDriveSyncCoordinator.runSync(
            runtimeMode: runtimeMode,
            sandbox: targetSandbox,
            isManual: isManual,
            isExtractionActiveOrBusy: { busyFlag.get() },
            aiBridge: aiBridge,
            coffeeHubAiBridge: coffeeHubAiBridge,
            unsettledShotIds: unsettledIds,
            reason: reason
        )

        if case .succeeded(let summary) = result,
           summary.localChangesApplied,
           runtimeMode == .live,
           sandbox == targetSandbox,
           !isDeviceBusyForCloudDriveSync {
            await reloadStoresAfterCloudDriveSync()
        }

        return result
    }

    func makeCoffeeHubAiProfileBridgeIfAvailable(
        for targetSandbox: StorageSandbox
    ) -> (any CoffeeHubAiProfileSyncBridge)? {
        guard targetSandbox.mode == .live,
              let ai = aiCoordinator,
              let profileStore = ai.profileStore else {
            return nil
        }
        return CoffeeHubAiProfileSyncBridgeAdapter(
            sandbox: targetSandbox,
            profileStore: profileStore,
            keyStore: ai.keyStore
        )
    }

    func makePortableAiSyncBridgeIfAvailable(for targetSandbox: StorageSandbox) -> (any CloudDriveAiSyncBridge)? {
        guard targetSandbox.mode == .live,
              let ai = aiCoordinator,
              let profileStore = ai.profileStore else {
            return nil
        }
        let activeProfileId = ai.activeProfile.id
        let activeModelId = ai.activeProfile.modelId
        let previewProvider = makePortableAiSyncPreviewImageDataProvider(for: targetSandbox)
        return PortableAiSessionSync(
            sandbox: targetSandbox,
            sessionStore: ai.sessionStore,
            profileStore: profileStore,
            extraKnownSlotsProvider: { [(activeProfileId, activeModelId)] },
            previewImageDataProvider: previewProvider
        )
    }

    /// Reloads local domain stores & AI projections cleanly after remote cloud or LAN changes land on disk,
    /// without tearing down active BLE sessions.
    func reloadStoresAfterCloudDriveSync() async {
        isApplyingCloudDriveSyncReload = true
        defer { isApplyingCloudDriveSyncReload = false }

        await DomainEditorDraftTokens.shared.invalidateAll()
        setShotHistoryStoreInternal(try? ShotHistoryStore(sandbox: sandbox))
        await instantiateM2Stores(sandbox: sandbox)
        await defaultBeanPreferenceStore?.reloadAfterExternalChange()
        await shotReviewAttemptsStore?.reloadFromDisk()
        await aiAnalysisReportStore?.reloadFromDisk()
        await reloadPreferencesFromExtension()
        await reloadM2PreferencesAndSnapshots()
        await refreshHistory()

        if let ai = aiCoordinator, !ai.isStreaming, !ai.isExtractingDocument {
            await ai.reloadAfterBackupRestore(
                retainedShotIds: Set(historyEntries.map(\.id)),
                shotReviewAttemptsStore: shotReviewAttemptsStore,
                aiAnalysisReportStore: aiAnalysisReportStore,
                mockStores: nil
            )
            ai.syncCompletionReviewResult(from: shotReviewAttempts)
        }
    }

    // MARK: - Automatic `@Observable` Local Change & Deferred Flush Observation

    private func startCloudDriveLocalChangeObservation() {
        guard !cloudDriveObservationArmed else { return }
        cloudDriveObservationArmed = true
        armNextCloudDriveObservationPass()
    }

    private func armNextCloudDriveObservationPass() {
        guard cloudDriveObservationArmed else { return }
        let wasBusy = isDeviceBusyForCloudDriveSync
        withObservationTracking {
            // Observe synced domain projections + extraction busy state so any local edit across
            // M1/M2/M5/M7 automatically triggers a 4s debounced sync, and deferred syncs flush
            // as soon as an active shot settles.
            _ = self.customCurves
            _ = self.userSequences
            _ = self.beanBalances
            _ = self.beanInventoryEvents
            _ = self.beanMetadataSnapshot
            _ = self.brewJournalEntries
            _ = self.shotReviewAttempts
            _ = self.aiAnalysisReports
            _ = self.pageBackgroundConfig
            _ = self.appearance
            _ = self.fontSize
            _ = self.language
            _ = self.navigationVisibility
            _ = self.chartSeriesSelection
            _ = self.chartAdaptiveSmoothingEnabled
            _ = self.ghostReferenceEnabled
            _ = self.pinnedGhostShotId
            _ = self.quickSlotBindings
            _ = self.activeCurveId
            _ = self.defaultBeanConfig
            _ = self.todayMenuSnapshot
            _ = self.brewFeedbackEnabled
            _ = self.shotShareOptions
            _ = self.curveShareOptions
            _ = self.shotState
            _ = self.manualShotActive
            _ = self.rightLeverAutoActive
            _ = self.isBackupOperationInFlight
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowBusy = self.isDeviceBusyForCloudDriveSync
                self.updateLanFullSyncHostBusyFlag()
                if wasBusy && !nowBusy {
                    if self.cloudDriveSyncCoordinator.hasPendingDeferredSync {
                        self.cloudDriveSyncCoordinator.clearDeferredSyncFlag()
                        if self.runtimeMode == .live && self.cloudDriveSyncCoordinator.settings.enabled {
                            _ = await self.performCloudDriveSync(isManual: false, reason: "deferred_after_extraction")
                        }
                    }
                    if self.lanFullSyncCoordinator.hasPendingDeferredSync {
                        self.lanFullSyncCoordinator.clearDeferredSyncFlag()
                        if self.runtimeMode == .live && self.lanFullSyncCoordinator.canAutoSync {
                            _ = await self.performLanFullSync(isManual: false, reason: "deferred_after_extraction")
                        }
                    }
                } else {
                    self.notifyCloudDriveLocalChange(reason: "observed_store_change")
                }
                self.armNextCloudDriveObservationPass()
            }
        }
    }
}

private final class CloudDriveBusyFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var busy: Bool

    init(initial: Bool) {
        self.busy = initial
    }

    func set(_ value: Bool) {
        lock.lock()
        busy = value
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return busy
    }
}
