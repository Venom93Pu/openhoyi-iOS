import Foundation
import HoyiAI
import HoyiData
import HoyiNetwork
#if canImport(UIKit)
import UIKit
#endif

// MARK: - AppShellStore LAN Full Cross-Device Incremental Sync Integration

extension AppShellStore {
    var lanFullSyncLocalDeviceId: String {
        cloudDriveSyncCoordinator.settings.deviceId
    }

    var lanFullSyncExpectedBuildType: String {
        LanWireIdentity.forMode(runtimeMode, deviceClass: AppLanCoordinator.currentDeviceClass()).serverBuildType
    }

    var lanFullSyncLocalDeviceName: String {
        if let alias = lanCoordinator?.displayAlias, !alias.isEmpty {
            return alias
        }
        #if canImport(UIKit)
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        #endif
        return AppLanCoordinator.currentDeviceClass().defaultDisplayName
    }

    // MARK: - Host Bridge Attachment (`.live` only)

    func attachLanFullSyncHostBridgeIfEligible(to coordinator: AppLanCoordinator) async {
        updateLanFullSyncHostBusyFlag()
        guard runtimeMode == .live, sandbox.mode == .live else {
            await coordinator.setFullSyncDelegate(nil)
            return
        }

        let targetSandbox = sandbox
        let deviceId = lanFullSyncLocalDeviceId
        let busyBox = lanFullSyncHostBusyBox

        let bridge = LanFullSyncHostBridge(
            sandbox: targetSandbox,
            deviceId: deviceId,
            deviceNameProvider: { [weak self] in
                await MainActor.run {
                    self?.lanFullSyncLocalDeviceName ?? AppLanCoordinator.currentDeviceClass().defaultDisplayName
                }
            },
            hostAllowsAppearanceSync: { [weak self] in
                await MainActor.run {
                    self?.lanFullSyncCoordinator.settings.hostAllowsAppearanceSync ?? true
                }
            },
            isExtractionActive: {
                busyBox.get()
            },
            aiBridgeProvider: { [weak self] in
                await MainActor.run {
                    self?.makePortableAiSyncBridgeIfAvailable(for: targetSandbox)
                }
            },
            onHostStoresMutated: { [weak self] summary in
                guard summary.localChangesApplied else { return }
                await MainActor.run { [weak self] in
                    guard let self,
                          self.runtimeMode == .live,
                          self.sandbox == targetSandbox,
                          !self.isDeviceBusyForCloudDriveSync else {
                        return
                    }
                    Task { @MainActor [weak self] in
                        await self?.reloadStoresAfterCloudDriveSync()
                    }
                }
            }
        )
        await coordinator.setFullSyncDelegate(bridge)
    }

    func updateLanFullSyncHostBusyFlag() {
        lanFullSyncHostBusyBox.set(isDeviceBusyForCloudDriveSync || runtimeMode != .live)
    }

    // MARK: - Lifecycle Hooks

    func bootstrapLanFullSync() async {
        guard isBootstrapped else { return }
        updateLanFullSyncHostBusyFlag()
        guard runtimeMode == .live else {
            lanFullSyncCoordinator.cancelDebouncedSync()
            lanFullSyncCoordinator.stopDiscovery()
            return
        }
        if lanFullSyncCoordinator.isPaired {
            lanFullSyncCoordinator.startDiscovery(
                excludeServerId: lanCoordinator?.beanShelfServerId,
                expectedBuildType: lanFullSyncExpectedBuildType
            )
            if lanFullSyncCoordinator.canAutoSync {
                _ = await performLanFullSync(isManual: false, reason: "app_launch")
            }
        }
    }

    func handleLanFullSyncForegroundChange(isActive: Bool) {
        updateLanFullSyncHostBusyFlag()
        if !isActive {
            lanFullSyncCoordinator.cancelDebouncedSync()
            lanFullSyncCoordinator.stopDiscovery()
            return
        }
        guard isBootstrapped, runtimeMode == .live else { return }
        if lanFullSyncCoordinator.isPaired {
            lanFullSyncCoordinator.startDiscovery(
                excludeServerId: lanCoordinator?.beanShelfServerId,
                expectedBuildType: lanFullSyncExpectedBuildType
            )
            if lanFullSyncCoordinator.canAutoSync {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.performLanFullSync(isManual: false, reason: "foreground_active")
                }
            }
        }
    }

    func handleLanFullSyncRuntimeModeChanged() {
        updateLanFullSyncHostBusyFlag()
        lanFullSyncCoordinator.cancelDebouncedSync()
        if runtimeMode != .live {
            lanFullSyncCoordinator.stopDiscovery()
            return
        }
        if isBootstrapped && lanFullSyncCoordinator.isPaired {
            lanFullSyncCoordinator.startDiscovery(
                excludeServerId: lanCoordinator?.beanShelfServerId,
                expectedBuildType: lanFullSyncExpectedBuildType
            )
            if lanFullSyncCoordinator.canAutoSync {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.performLanFullSync(isManual: false, reason: "switched_to_live")
                }
            }
        }
    }

    func notifyLanFullSyncShotSettled() {
        updateLanFullSyncHostBusyFlag()
        guard isBootstrapped,
              runtimeMode == .live,
              lanFullSyncCoordinator.canAutoSync else {
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.performLanFullSync(isManual: false, reason: "shot_settled")
        }
    }

    func notifyLanFullSyncLocalChange(reason: String) {
        updateLanFullSyncHostBusyFlag()
        guard isBootstrapped,
              runtimeMode == .live,
              !isSwitchingMode,
              !isBackupOperationInFlight,
              !isApplyingCloudDriveSyncReload,
              lanFullSyncCoordinator.canAutoSync else {
            return
        }
        if isDeviceBusyForCloudDriveSync {
            lanFullSyncCoordinator.markDeferredSyncNeeded()
            return
        }
        lanFullSyncCoordinator.scheduleDebouncedSync(reason: reason) { [weak self] in
            guard let self else { return }
            _ = await self.performLanFullSync(isManual: false, reason: "debounced:\(reason)")
        }
    }

    // MARK: - Pairing Sheet & User Actions

    func presentLanFullSyncPairing(prefill: SyncPairingQRPayload? = nil) {
        guard !isNavigationLocked else { return }
        pendingLanFullSyncPairRequest = LanFullSyncPairLaunchRequest(prefill: prefill)
    }

    func dismissLanFullSyncPairing() {
        pendingLanFullSyncPairRequest = nil
    }

    func setLanFullSyncAutoEnabled(_ enabled: Bool) {
        lanFullSyncCoordinator.setAutoSyncEnabled(enabled)
        if enabled && runtimeMode == .live && lanFullSyncCoordinator.isPaired {
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performLanFullSync(isManual: false, reason: "auto_enabled")
            }
        }
    }

    func setLanFullSyncAppearanceAndWallpaper(_ enabled: Bool) {
        lanFullSyncCoordinator.setSyncAppearanceAndWallpaper(enabled)
        lanFullSyncCoordinator.setHostAllowsAppearanceSync(enabled)
        notifyLanFullSyncLocalChange(reason: "appearance_sync_toggled")
    }

    func unpairLanFullSyncHost() {
        lanFullSyncCoordinator.unpair(credentialVault: credentialVault)
        lanFullSyncCoordinator.stopDiscovery()
    }

    @discardableResult
    func runLanFullSyncNow() async -> LanFullSyncRunResult {
        await performLanFullSync(isManual: true, reason: "manual_now")
    }

    func pairLanFullSyncWithPin(
        host: String,
        port: Int,
        pin: String
    ) async throws -> LanFullSyncPairedHost {
        let versionName = makeTraceAppInfoInternal().versionName
        let paired = try await lanFullSyncCoordinator.pairWithPin(
            host: host,
            port: port,
            pin: pin,
            clientId: lanFullSyncLocalDeviceId,
            clientAppId: LanWireIdentity.liveServerAppId,
            clientVersionName: versionName,
            clientDeviceName: lanFullSyncLocalDeviceName,
            expectedBuildType: lanFullSyncExpectedBuildType,
            credentialVault: credentialVault
        )
        if runtimeMode == .live {
            lanFullSyncCoordinator.startDiscovery(
                excludeServerId: lanCoordinator?.beanShelfServerId,
                expectedBuildType: lanFullSyncExpectedBuildType
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performLanFullSync(isManual: true, reason: "paired_initial")
            }
        }
        return paired
    }

    func requestLanFullSyncManualApproval(
        host: String,
        port: Int
    ) async throws -> (pairSessionId: String, hello: HelloResponse, expiresInSeconds: Int) {
        let versionName = makeTraceAppInfoInternal().versionName
        return try await lanFullSyncCoordinator.requestManualApproval(
            host: host,
            port: port,
            clientId: lanFullSyncLocalDeviceId,
            clientAppId: LanWireIdentity.liveServerAppId,
            clientVersionName: versionName,
            clientDeviceName: lanFullSyncLocalDeviceName,
            expectedBuildType: lanFullSyncExpectedBuildType
        )
    }

    func pollLanFullSyncManualApproval(
        host: String,
        port: Int,
        pairSessionId: String,
        hello: HelloResponse
    ) async throws -> LanFullSyncPairedHost? {
        guard let paired = try await lanFullSyncCoordinator.pollManualApproval(
            host: host,
            port: port,
            clientId: lanFullSyncLocalDeviceId,
            pairSessionId: pairSessionId,
            hello: hello,
            credentialVault: credentialVault
        ) else {
            return nil
        }
        if runtimeMode == .live {
            lanFullSyncCoordinator.startDiscovery(
                excludeServerId: lanCoordinator?.beanShelfServerId,
                expectedBuildType: lanFullSyncExpectedBuildType
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.performLanFullSync(isManual: true, reason: "paired_approval_initial")
            }
        }
        return paired
    }

    // MARK: - Core Sync Execution

    @discardableResult
    func performLanFullSync(isManual: Bool, reason: String) async -> LanFullSyncRunResult {
        updateLanFullSyncHostBusyFlag()
        guard runtimeMode == .live, sandbox.mode == .live else {
            return .pausedMock
        }
        guard !isDeviceBusyForCloudDriveSync else {
            lanFullSyncCoordinator.markDeferredSyncNeeded()
            return .pausedBrewing
        }

        let targetSandbox = sandbox
        let aiBridge = makePortableAiSyncBridgeIfAvailable(for: targetSandbox)
        let busyFlag = LanFullSyncBusyFlagBox(initial: isDeviceBusyForCloudDriveSync)
        let busyWatcher = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                let busy = self.isDeviceBusyForCloudDriveSync || self.runtimeMode != .live
                busyFlag.set(busy)
                self.lanFullSyncHostBusyBox.set(busy)
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        defer { busyWatcher.cancel() }

        let result = await lanFullSyncCoordinator.runSync(
            runtimeMode: runtimeMode,
            sandbox: targetSandbox,
            localDeviceId: lanFullSyncLocalDeviceId,
            expectedBuildType: lanFullSyncExpectedBuildType,
            credentialVault: credentialVault,
            isManual: isManual,
            isExtractionActiveOrBusy: { busyFlag.get() },
            aiBridge: aiBridge
        )

        if case .succeeded(let summary) = result,
           summary.localSummary.localChangesApplied,
           runtimeMode == .live,
           sandbox == targetSandbox,
           !isDeviceBusyForCloudDriveSync {
            await reloadStoresAfterCloudDriveSync()
        }

        return result
    }
}
