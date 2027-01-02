import Foundation
import HoyiBluetooth
import HoyiData
import HoyiDiagnostics
import HoyiNetwork
import HoyiPresentation
import HoyiProtocol
import HoyiSession

// MARK: - Open MCP Native Editor Proposal Handoff Request

/// Active Open MCP proposal handoff request consumed by `AdaptiveRootShell` and `AiEditorHandoffSheetHost`.
/// Carries the proposing client's identity alongside the shared `AiEditorHandoffRequest` one-shot draft token.
struct McpEditorHandoffRequest: Identifiable, Equatable, Sendable {
    let id: String
    let proposalId: String
    let clientId: String
    let clientName: String
    let handoff: AiEditorHandoffRequest

    init(
        id: String = UUID().uuidString.lowercased(),
        proposalId: String,
        clientId: String,
        clientName: String,
        handoff: AiEditorHandoffRequest
    ) {
        self.id = id
        self.proposalId = proposalId
        self.clientId = clientId
        self.clientName = clientName
        self.handoff = handoff
    }
}

// MARK: - AppShellStore M5c LAN Lifecycle, Backup Barriers, Proposal Handoff & Device Bridge

extension AppShellStore {
    // MARK: - UI Convenience Projections

    var isAnyLanServiceRunning: Bool {
        lanCoordinator?.isAnyServiceRunning ?? false
    }

    var hasLanInFlightWriteTransaction: Bool {
        lanCoordinator?.hasInFlightWriteTransaction ?? false
    }

    var lanPendingAttentionCount: Int {
        lanCoordinator?.pendingAttentionCount ?? 0
    }

    // MARK: - Scene Phase & Export / Restore Concurrency Barriers

    /// Routes SwiftUI `scenePhase` into `AppLanCoordinator`:
    /// `.inactive` is strictly a NO-OP; `.background` triggers bounded `<= 15s` drain & teardown;
    /// `.active` rebuilds only if previously suspended.
    func handleLanScenePhaseChange(isActive: Bool, isBackground: Bool) {
        if isBackground && isShotCameraCompanionActive {
            Task { @MainActor [weak self] in
                await self?.exitShotCameraCompanionMode()
            }
        }
        lanCoordinator?.handleScenePhaseChange(isActive: isActive, isBackground: isBackground)
    }

    /// Wraps manual and automatic `exportBackup` in a lightweight LAN write-pause barrier (`503` for new writes,
    /// drains in-flight writes WITHOUT tearing down `NWListener` or SSE), guaranteeing cross-file snapshot consistency
    /// between `bean_inventory_v1.bin` and `files/bean_sync_links_v1.json`.
    func withLanExportWriteBarrier<T>(_ operation: () async throws -> T) async rethrows -> T {
        guard let coordinator = lanCoordinator else {
            return try await operation()
        }
        _ = await coordinator.pauseWritesForBackupExport(maxDrainSeconds: 10)
        do {
            let result = try await operation()
            await coordinator.resumeWritesAfterBackupExport()
            return result
        } catch {
            await coordinator.resumeWritesAfterBackupExport()
            throw error
        }
    }

    /// Invoked BEFORE `AppBackupEngine.restoreBackup` touches disk.
    func prepareLanForBackupRestore() async {
        cancelAllLanShotUpdatedDebounces()
        closeMcpEditorHandoff()
        if let coordinator = lanCoordinator {
            await coordinator.prepareForBackupRestore(maxDrainSeconds: 15)
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
        syncIdleTimer()
    }

    /// Invoked AFTER `AppBackupEngine.restoreBackup` completes — MUST run on BOTH success AND `catch` rollback paths.
    func reloadLanAfterBackupRestore() async {
        let updatedStores = makeCurrentLanDomainStores()
        if let coordinator = lanCoordinator {
            await coordinator.reloadAfterBackupRestore(
                isForeground: appInForegroundInternal,
                updatedStores: updatedStores
            )
            await attachLanFullSyncHostBridgeIfEligible(to: coordinator)
            await attachShotCameraServerDelegateIfAvailable(to: coordinator)
            await coordinator.engine.openMcpToolRegistry.setCoffeeHubLabRoastCache(coffeeHubLabRoastCacheStore)
        }
        syncIdleTimer()
        forwardCurrentDeviceTelemetryToLanIfActive()
    }

    /// Bootstraps `AppLanCoordinator` for the newly activated `.live` or `.mock` sandbox.
    func bootstrapLanForCurrentSandbox() async {
        let targetMode = runtimeMode
        let targetSandbox = sandbox
        guard let stores = makeCurrentLanDomainStores() else { return }

        let bridge = AppHoyiNetworkDeviceBridge(store: self, expectedSandbox: targetSandbox)
        let versionName = makeTraceAppInfoInternal().versionName

        do {
            let coordinator = try AppLanCoordinator(
                sandbox: targetSandbox,
                preferencesStore: preferencesStore,
                credentialVault: credentialVault,
                stores: stores,
                deviceBridge: bridge,
                traceStore: traceStore,
                serverVersionName: versionName,
                onIdleTimerEligibilityChanged: { [weak self] in
                    self?.syncIdleTimer()
                },
                onLocalDataMutated: { [weak self] domain in
                    await self?.handleLanLocalDataMutation(domain: domain)
                }
            )
            setLanCoordinatorInternal(coordinator)
            await attachLanFullSyncHostBridgeIfEligible(to: coordinator)
            await attachShotCameraServerDelegateIfAvailable(to: coordinator)
            await coordinator.engine.openMcpToolRegistry.setCoffeeHubLabRoastCache(coffeeHubLabRoastCacheStore)
            await coordinator.bootstrap(isForeground: appInForegroundInternal)
            guard runtimeMode == targetMode, sandbox == targetSandbox else {
                await coordinator.teardownForSandboxSwitch()
                return
            }
            syncIdleTimer()
            forwardCurrentDeviceTelemetryToLanIfActive()
        } catch {
            statusBannerMessage = error.localizedDescription
        }
    }

    /// Tears down LAN listeners, SSE connections, transient PINs/sessions/nonces, and draft tokens before sandbox switch.
    func teardownLanForSandboxSwitch() async {
        cancelAllLanShotUpdatedDebounces()
        closeMcpEditorHandoff()
        if let existing = lanCoordinator {
            setLanCoordinatorInternal(nil)
            await existing.teardownForSandboxSwitch()
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
        syncIdleTimer()
    }

    // MARK: - Open MCP Proposal Inbox -> Shared Native Editor Handoff (Zero Auto-Write)

    /// Validates an `OpenMcpProposalInbox.Entry`, stages a one-shot `DomainEditorDraftTokens.shared` token,
    /// and sets `activeMcpEditorHandoffRequest` so Wave 3B UI presents the matching native editor.
    /// Marks the proposal `.expired` if the underlying record changed before review.
    @discardableResult
    func openMcpProposalForReview(_ entry: OpenMcpProposalInbox.Entry) async -> Bool {
        guard entry.status == .pending else { return false }
        let expectedSandbox = sandbox
        let proposalId = entry.proposalId
        let coordinator = lanCoordinator

        let originCurrent: @Sendable () async -> Bool = { [weak self, coordinator] in
            let sameSandbox = await MainActor.run { self?.sandbox == expectedSandbox }
            guard sameSandbox else { return false }
            guard let coordinator else { return false }
            let latest = await coordinator.findProposal(proposalId: proposalId)
            return latest?.status == .pending
        }

        do {
            let target: AiEditorHandoffRequest.Target
            switch entry.domain {
            case .curve:
                guard let customStore = customCurveStore,
                      let proposal = try entry.decodeCurveProposal() else {
                    await lanCoordinator?.markProposalExpired(proposalId: proposalId)
                    return false
                }
                let catalog = factoryCurveCatalog
                let localeIsZh = (language == .chinese)
                let token = try await DomainEditorDraftTokens.shared.putCurve(
                    proposal: proposal,
                    store: customStore,
                    resolveFactory: { id in catalog?.curve(id: id) },
                    originCurrent: originCurrent,
                    resolveAdvancedPreset: { id in
                        guard let spec = AdvancedCurveCatalog.template(for: id) else { return nil }
                        return try? AdvancedCurveCatalog.toDocument(spec, localeIsZh: localeIsZh)
                    }
                )
                target = .customCurve(proposalId: proposalId, proposal: proposal, draftToken: token)

            case .sequence:
                guard let seqStore = curveSequenceStore else {
                    await lanCoordinator?.markProposalExpired(proposalId: proposalId)
                    return false
                }
                let rev = await seqStore.revision
                guard let proposal = try entry.decodeSequenceProposal(expectedRevision: rev) else {
                    await lanCoordinator?.markProposalExpired(proposalId: proposalId)
                    return false
                }
                let token = try await DomainEditorDraftTokens.shared.putSequence(
                    proposal: proposal,
                    store: seqStore,
                    originCurrent: originCurrent
                )
                target = .curveSequence(proposalId: proposalId, proposal: proposal, draftToken: token)

            case .bean:
                guard let inventory = beanInventoryStore,
                      let metadata = beanMetadataStore,
                      let proposal = try entry.decodeBeanProposal() else {
                    await lanCoordinator?.markProposalExpired(proposalId: proposalId)
                    return false
                }
                let token = try await DomainEditorDraftTokens.shared.putBean(
                    proposal: proposal,
                    beanExists: { beanId in
                        await inventory.batches().contains { $0.batch.bean.id == beanId }
                    },
                    originCurrent: originCurrent,
                    currentFlavor: { beanId in
                        await metadata.flavorOf(beanId)
                    },
                    currentEditSnapshot: { batchId in
                        guard let batch = await inventory.batches().first(where: { $0.batch.id == batchId })?.batch else {
                            return nil
                        }
                        let beanMeta = await metadata.all()[batch.bean.id] ?? BeanMetadata()
                        let batchMeta = await metadata.allBatches()[batch.id] ?? BatchMetadata()
                        return DomainBeanEditSnapshot.from(batch: batch, beanMeta: beanMeta, batchMeta: batchMeta)
                    }
                )
                target = .bean(proposalId: proposalId, proposal: proposal, draftToken: token)

            case .brewReview:
                guard let journal = brewJournalStore,
                      let proposal = try entry.decodeReviewProposal() else {
                    await lanCoordinator?.markProposalExpired(proposalId: proposalId)
                    return false
                }
                let token = try await DomainEditorDraftTokens.shared.putReview(
                    proposal: proposal,
                    journal: journal,
                    originCurrent: originCurrent
                )
                target = .brewReview(proposalId: proposalId, proposal: proposal, draftToken: token)
            }

            activeMcpEditorHandoffRequest = McpEditorHandoffRequest(
                proposalId: entry.proposalId,
                clientId: entry.clientId,
                clientName: entry.clientName,
                handoff: AiEditorHandoffRequest(target: target)
            )
            return true
        } catch {
            await lanCoordinator?.markProposalExpired(proposalId: proposalId)
            return false
        }
    }

    func dismissMcpProposal(proposalId: String) async {
        if activeMcpEditorHandoffRequest?.proposalId == proposalId {
            closeMcpEditorHandoff()
        }
        await lanCoordinator?.dismissProposal(proposalId: proposalId)
    }

    func closeMcpEditorHandoff() {
        guard let existing = activeMcpEditorHandoffRequest else { return }
        activeMcpEditorHandoffRequest = nil
        let target = existing.handoff.target
        Task {
            switch target {
            case .customCurve(_, _, let token):
                await DomainEditorDraftTokens.shared.removeCurve(token: token)
            case .bean(_, _, let token):
                await DomainEditorDraftTokens.shared.removeBean(token: token)
            case .curveSequence(_, _, let token):
                await DomainEditorDraftTokens.shared.removeSequence(token: token)
            case .brewReview(_, _, let token):
                await DomainEditorDraftTokens.shared.removeReview(token: token)
            }
        }
    }

    func markMcpProposalStale(proposalId: String) async {
        await lanCoordinator?.markProposalExpired(proposalId: proposalId)
    }

    @discardableResult
    func commitMcpCurveDraft(
        proposalId: String,
        token: String,
        edited: CustomCurveDocument
    ) async throws -> CustomCurveDocument {
        guard let store = customCurveStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        let targetId = edited.id
        let canReplace = !(isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == targetId || activeCurveId == targetId || activeShotSequenceDoc?.id == targetId)))
        do {
            let saved = try await DomainEditorDraftTokens.shared.saveCurve(
                token: token,
                edited: edited,
                store: store,
                permitted: { canReplace }
            )
            if runtimeMode == .live,
               let bridge = liveBridge,
               !isShotActiveOrUnsettled && !isStartingExtraction && activeSequenceStatus == nil {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
            }
            await refreshCurveLibrarySnapshots()
            await lanCoordinator?.markProposalAccepted(proposalId: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if Self.isMcpStaleProposalError(err) {
                await lanCoordinator?.markProposalExpired(proposalId: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitMcpSequenceDraft(
        proposalId: String,
        token: String,
        edited: CurveSequenceDocument
    ) async throws -> CurveSequenceDocument {
        guard let store = curveSequenceStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        let targetId = edited.id
        let canReplace = !(isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == targetId || activeCurveId == targetId || activeShotSequenceDoc?.id == targetId)))
        do {
            let saved = try await DomainEditorDraftTokens.shared.saveSequence(
                token: token,
                edited: edited,
                store: store,
                permitted: { _ in canReplace }
            )
            if runtimeMode == .live,
               let bridge = liveBridge,
               !isShotActiveOrUnsettled && !isStartingExtraction && activeSequenceStatus == nil {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
            }
            await refreshCurveLibrarySnapshots()
            await lanCoordinator?.markProposalAccepted(proposalId: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if Self.isMcpStaleProposalError(err) {
                await lanCoordinator?.markProposalExpired(proposalId: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitMcpBeanDraft(
        proposalId: String,
        token: String,
        write: @escaping @Sendable () async throws -> Void
    ) async throws -> Bool {
        let committed = try await DomainEditorDraftTokens.shared.commitBean(
            token: token,
            write: write
        )
        if committed {
            await refreshBeanAndJournalSnapshots()
            await lanCoordinator?.markProposalAccepted(proposalId: proposalId)
        } else {
            await lanCoordinator?.markProposalExpired(proposalId: proposalId)
        }
        return committed
    }

    @discardableResult
    func commitMcpBrewReviewDraft(
        proposalId: String,
        shotId: String,
        token: String,
        edited: BrewJournalNotes
    ) async throws -> Bool {
        guard let journal = brewJournalStore else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        let saved = try await DomainEditorDraftTokens.shared.saveReview(
            token: token,
            edited: edited,
            journal: journal
        )
        if saved {
            await refreshBeanAndJournalSnapshots()
            await lanCoordinator?.markProposalAccepted(proposalId: proposalId)
            await lanCoordinator?.emitShotUpdated(shotId: shotId, notesSummary: edited.taste)
        } else {
            await lanCoordinator?.markProposalExpired(proposalId: proposalId)
        }
        return saved
    }

    // MARK: - Device Telemetry & Post-Shot Event Forwarding

    /// Feeds the latest device telemetry snapshot to `LanEcosystemCoordinator` when Open MCP is running.
    /// Skips actor hops completely when Open MCP is inactive so Mock quiet-idle UITests stay zero-overhead.
    func forwardCurrentDeviceTelemetryToLanIfActive() {
        guard let coordinator = lanCoordinator, coordinator.openMcpState.isRunning else { return }
        let source = buildCurrentMcpTelemetrySourceSnapshot()
        Task {
            await coordinator.observeDeviceTelemetry(source)
        }
    }

    func notifyLanShotCompleted(
        shotId: String,
        curveId: String,
        elapsedMs: Int64,
        finalWeightHundredths: Int?
    ) async {
        guard let coordinator = lanCoordinator else { return }
        if let journal = brewJournalStore, await journal.isHiddenRinse(id: shotId) {
            return
        }
        let entry = await brewJournalStore?.find(id: shotId)
        let curveName = resolveCurveDisplayName(for: curveId)
        await coordinator.emitShotCompleted(
            shotId: shotId,
            curveId: curveId,
            curveName: curveName,
            elapsedMs: elapsedMs,
            finalWeightHundredths: finalWeightHundredths,
            beanId: entry?.notes.beanId,
            beanName: entry?.notes.beanName,
            doseMg: entry?.notes.doseMg
        )
    }

    /// 5-second UI debounce for interactive brew-note edits before emitting `shot.updated`.
    func scheduleLanShotUpdatedEvent(shotId: String) {
        guard lanCoordinator != nil else { return }
        lanShotUpdatedDebounceTasks[shotId]?.cancel()
        let expectedSandbox = sandbox
        lanShotUpdatedDebounceTasks[shotId] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.sandbox == expectedSandbox else { return }
            self.lanShotUpdatedDebounceTasks.removeValue(forKey: shotId)
            let taste = self.brewJournalEntries[shotId]?.notes.taste
            await self.lanCoordinator?.emitShotUpdated(shotId: shotId, notesSummary: taste)
        }
    }

    func notifyLanShotReverted(shotId: String, reason: String?) async {
        await lanCoordinator?.emitShotReverted(shotId: shotId, reason: reason)
    }

    private func cancelAllLanShotUpdatedDebounces() {
        for task in lanShotUpdatedDebounceTasks.values {
            task.cancel()
        }
        lanShotUpdatedDebounceTasks.removeAll()
    }

    private func handleLanLocalDataMutation(domain: String) async {
        switch domain {
        case "beanshelf", "beans", "notes":
            await refreshBeanAndJournalSnapshots()
            await refreshHistory()
        case "curves", "sequences":
            await refreshCurveLibrarySnapshots()
        default:
            await refreshBeanAndJournalSnapshots()
            await refreshCurveLibrarySnapshots()
        }
    }

    // MARK: - Domain Store Bundle Builder

    func makeCurrentLanDomainStores() -> LanDomainStores? {
        if beanSyncLinkStore == nil {
            beanSyncLinkStore = try? BeanSyncLinkStore(sandbox: sandbox)
        }
        guard let beanInventory = beanInventoryStore,
              let beanMetadata = beanMetadataStore,
              let beanPreparation = beanPreparationStore,
              let shotHistory = shotHistoryStore,
              let brewJournal = brewJournalStore,
              let shotReviews = shotReviewAttemptsStore,
              let customCurves = customCurveStore,
              let curveSequences = curveSequenceStore,
              let beanSyncLinks = beanSyncLinkStore else {
            return nil
        }
        let catalog = factoryCurveCatalog ?? (try? BundledFactoryCurveCatalog.loadBundled())
        guard let resolvedCatalog = catalog else { return nil }

        return LanDomainStores(
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            beanSyncLinks: beanSyncLinks,
            factoryCatalog: resolvedCatalog,
            defaultBeanPreference: defaultBeanPreferenceStore,
            samplesProvider: { shotId in
                (try? await shotHistory.loadSamples(id: shotId)) ?? []
            },
            curveMetaProvider: { curveId in
                if curveId == ShotHistoryStore.manualCurveId {
                    return BeanShelfCurveMeta(curveName: "手动拨杆", mode: SyncProtocol.brewModeManualLever)
                }
                if curveId == ShotHistoryStore.leverAutoCurveId {
                    return BeanShelfCurveMeta(curveName: "右拨杆自动", mode: SyncProtocol.brewModeRightLever)
                }
                if let preset = CurveSequenceCatalog.find(id: curveId) {
                    let mode = preset.mode == .customGroup ? SyncProtocol.brewModeCustomGroup : SyncProtocol.brewModeAutoPour
                    return BeanShelfCurveMeta(curveName: preset.name, mode: mode, targetTempC: preset.initialTemperatureC)
                }
                if let seq = await curveSequences.find(id: curveId) {
                    let mode = seq.mode == .customGroup ? SyncProtocol.brewModeCustomGroup : SyncProtocol.brewModeAutoPour
                    return BeanShelfCurveMeta(curveName: seq.name, mode: mode, targetTempC: seq.initialTemperatureC)
                }
                if let spec = AdvancedCurveCatalog.template(for: curveId) {
                    return BeanShelfCurveMeta(
                        curveName: spec.name(localeIsZh: true),
                        mode: SyncProtocol.brewModeEspresso,
                        targetTempC: spec.temperatureC
                    )
                }
                if let custom = await customCurves.find(id: curveId) {
                    return BeanShelfCurveMeta(
                        curveName: custom.name,
                        mode: SyncProtocol.brewModeEspresso,
                        targetTempC: custom.temperatureC
                    )
                }
                if let factory = resolvedCatalog.curve(id: curveId) {
                    return BeanShelfCurveMeta(
                        curveName: factory.name,
                        mode: SyncProtocol.brewModeEspresso,
                        targetTempC: factory.temperatureC
                    )
                }
                return BeanShelfCurveMeta.defaultResolve(curveId: curveId)
            }
        )
    }

    // MARK: - Telemetry Snapshot Builder & Gated MCP Hardware Actions

    func buildCurrentMcpTelemetrySourceSnapshot() -> McpLiveTelemetrySourceSnapshot {
        McpLiveTelemetrySourceSnapshot(
            coffeeState: coffeeState,
            coffeeFrame: latestCoffeeFrame,
            coffeeAtMs: effectiveCoffeeAtMsInternal,
            alarmBits: latestAlarmBits,
            alarmAtMs: effectiveAlarmAtMsInternal,
            settings: latestSettings,
            settingsAtMs: effectiveSettingsAtMsInternal,
            scaleState: scaleState,
            scaleObservation: latestScaleObservation,
            autoReconnectPausedCoffee: coffeeAutoConnectPausedRemainingSec != nil,
            autoReconnectPausedScale: scaleAutoConnectPausedRemainingSec != nil,
            nowMonotonicMs: currentMonotonicNowMsInternal
        )
    }

    func disconnectCoffeeForMcpInternal() async -> Result<Void, McpControlError> {
        let now = monotonicNowMsInternal()
        if runtimeMode == .mock {
            guard let mock = mockRuntime else {
                return .failure(McpControlError(reason: "service_unavailable", message: "Mock runtime unavailable."))
            }
            pauseCoffeeAutoConnectForManualDisconnectInternal(nowMs: now)
            await mock.setCoffeeState(.disconnected)
            clearCoffeeDeviceAddressForMcpDisconnectInternal()
            await refreshMockSnapshotFromExtension()
            return .success(())
        }
        guard let bridge = liveBridge else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Coffee machine service unavailable."))
        }
        pauseCoffeeAutoConnectForManualDisconnectInternal(nowMs: now)
        bumpLiveSnapshotEpochInternal()
        do {
            try await bridge.disconnectCoffee()
            guard ownsLiveBridgeInternal(bridge) else {
                return .failure(McpControlError(reason: "service_unavailable", message: "Runtime switched during disconnect."))
            }
            bumpLiveSnapshotEpochInternal()
            clearCoffeeDeviceAddressForMcpDisconnectInternal()
            await refreshLiveSnapshotFromExtension()
            return .success(())
        } catch {
            bumpLiveSnapshotEpochInternal()
            return .failure(McpControlError(reason: "disconnect_failed", message: String(describing: error)))
        }
    }

    func disconnectScaleForMcpInternal() async -> Result<Void, McpControlError> {
        let now = monotonicNowMsInternal()
        if runtimeMode == .mock {
            guard let mock = mockRuntime else {
                return .failure(McpControlError(reason: "service_unavailable", message: "Mock runtime unavailable."))
            }
            pauseScaleAutoConnectForManualDisconnectInternal(nowMs: now)
            await mock.setScaleConnected(false)
            clearScaleDeviceAddressForMcpDisconnectInternal()
            await refreshMockSnapshotFromExtension()
            return .success(())
        }
        guard let bridge = liveBridge else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Bluetooth scale service unavailable."))
        }
        pauseScaleAutoConnectForManualDisconnectInternal(nowMs: now)
        do {
            try await bridge.disconnectScale()
            guard ownsLiveBridgeInternal(bridge) else {
                return .failure(McpControlError(reason: "service_unavailable", message: "Runtime switched during disconnect."))
            }
            clearScaleDeviceAddressForMcpDisconnectInternal()
            await refreshLiveSnapshotFromExtension()
            return .success(())
        } catch {
            return .failure(McpControlError(reason: "disconnect_failed", message: String(describing: error)))
        }
    }

    private static func isMcpStaleProposalError(_ error: DomainProposalValidationError) -> Bool {
        switch error {
        case .draftExpired, .staleRevision, .baselineMismatch:
            return true
        case .payloadTooLarge, .duplicateKey, .invalidArguments, .targetInUse, .unavailable:
            return false
        }
    }
}

// MARK: - Live / Mock `HoyiNetworkDeviceBridge` (Strict 1:1 Raw Safety Gate Mapping)

@MainActor
private final class WeakLanAppShellStoreBox {
    weak var store: AppShellStore?

    init(_ store: AppShellStore) {
        self.store = store
    }
}

/// Bridges `HoyiNetwork` Open MCP device inspection and conservative hardware control (`disconnect_device`,
/// `sleep_coffee_machine`) to `LiveRuntimeBridge` (Live) or `MockDeviceRuntime` (Mock).
///
/// Safety red line:
/// - Live mode reads `LiveRuntimeBridge.remoteSleepGateSnapshot()` 1:1 (NEVER reusing `#371` UI-silenced
///   `unknownWriteKind`), double-checks `canAcceptRemoteSleepCommand()`, and calls
///   `enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false)`.
/// - Mock mode routes sleep strictly to `MockDeviceRuntime.sleepNow()`.
private struct AppHoyiNetworkDeviceBridge: HoyiNetworkDeviceBridge {
    private let box: WeakLanAppShellStoreBox
    private let expectedSandbox: StorageSandbox

    @MainActor
    init(store: AppShellStore, expectedSandbox: StorageSandbox) {
        self.box = WeakLanAppShellStoreBox(store)
        self.expectedSandbox = expectedSandbox
    }

    func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
        let context = await MainActor.run {
            () -> (
                valid: Bool,
                mode: AppRuntimeMode,
                liveBridge: LiveRuntimeBridge?,
                mockRuntime: MockDeviceRuntime?,
                autoReconnectPausedCoffee: Bool,
                autoReconnectPausedScale: Bool,
                targetWeightActive: Bool,
                mockSequenceActive: Bool,
                mockInjectedUnknown: Bool,
                mockBrewPrepState: BrewPreparation.State,
                mockTareState: StandaloneTare.State,
                nowMonoMs: Int64
            ) in
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (false, .live, nil, nil, false, false, false, false, false, .idle, .idle, 0)
            }
            return (
                true,
                store.runtimeMode,
                store.liveBridge,
                store.mockRuntime,
                store.coffeeAutoConnectPausedRemainingSec != nil,
                store.scaleAutoConnectPausedRemainingSec != nil,
                store.activeCurveHasTargetWeight && (store.isShotActiveOrUnsettled || store.scalePreflight),
                store.mockSequenceTask != nil || store.mockHotSwitchTask != nil,
                store.injectedUnknownActive,
                store.brewPreparationState,
                store.tareState,
                store.currentMonotonicNowMsInternal
            )
        }

        guard context.valid else {
            return McpRawDeviceSafetySnapshot(serviceAvailable: false)
        }

        if context.mode == .live {
            guard let bridge = context.liveBridge else {
                return McpRawDeviceSafetySnapshot(serviceAvailable: false)
            }
            // Strict 1:1 mapping from `@HoyiSessionActor` raw safety snapshot (NEVER `#371` UI-silenced fields).
            let gate = await bridge.remoteSleepGateSnapshot()
            let sleepStateName: String
            if gate.sleepWriteInProgress {
                sleepStateName = "WRITING"
            } else if gate.sleepStateRaw == 1 {
                sleepStateName = "ASLEEP"
            } else {
                sleepStateName = "IDLE"
            }

            return McpRawDeviceSafetySnapshot(
                nowMonotonicMs: gate.nowMonotonicMs,
                serviceAvailable: gate.serviceAvailable,
                coffeeState: gate.coffeeState,
                downlinkUnresponsive: gate.downlinkUnresponsive,
                observedFirmware: gate.observedFirmware,
                firmwareSupported: gate.firmwareSupported,
                sleepSupported: true,
                hasIdleTelemetry: gate.hasIdleTelemetry,
                lastIdleAtMs: gate.lastIdleAtMs,
                idleTelemetryFresh: gate.idleTelemetryFresh,
                lastCoffeeFrame: gate.lastCoffeeFrame,
                lastCoffeeAtMs: gate.lastCoffeeAtMs,
                sleepStateRaw: gate.sleepStateRaw,
                alarmBits: gate.alarmBits,
                blockingAlarm: gate.blockingAlarm,
                shotState: gate.shotState,
                sequenceActive: gate.sequenceActive,
                manualShotActive: gate.manualShotActive,
                pendingIdleFreshStartActive: gate.pendingIdleFreshStartActive,
                extractionActive: gate.extractionActive,
                brewPreparationState: gate.brewPreparationState,
                sleepWriteInProgress: gate.sleepWriteInProgress,
                anyControlWriteInFlight: gate.anyControlWriteInFlight,
                machineWriteRecoveryPending: gate.machineWriteRecoveryPending,
                restoredMachineWriteOrphan: gate.restoredMachineWriteOrphan,
                shotRecoveryPending: gate.shotRecoveryPending,
                restoredShotRecoveryOrphan: gate.restoredShotRecoveryOrphan,
                manualSafetyActive: gate.manualSafetyActive,
                anyWriteTrackerUnknown: gate.anyWriteTrackerUnknown,
                hasRawUnconfirmedMachineWrite: gate.hasRawUnconfirmedMachineWrite,
                canAcceptRemoteSleep: gate.canAcceptRemoteSleep,
                scaleState: gate.scaleState,
                scaleTareState: gate.scaleTareState,
                scaleTareInFlight: gate.scaleTareInFlight,
                scalePreflightActive: gate.scalePreflightActive,
                sequenceScaleModeActive: gate.sequenceScaleModeActive,
                targetWeightActive: context.targetWeightActive,
                autoReconnectPausedCoffee: context.autoReconnectPausedCoffee,
                autoReconnectPausedScale: context.autoReconnectPausedScale,
                sleepNowStateName: sleepStateName
            )
        }

        // Mock mode safety snapshot from `MockDeviceRuntime`
        guard let mock = context.mockRuntime else {
            return McpRawDeviceSafetySnapshot(serviceAvailable: false)
        }
        let snap = await mock.sample(now: context.nowMonoMs)
        let mockCoffeeState = await mock.coffeeState
        let mockScaleConnected = await mock.scaleConnected
        let mockIsSleeping = await mock.isSleeping
        let mockPreheatActive = await mock.preheatActive
        let mockShotState = await mock.shotState
        let mockManualLever = await mock.manualLeverActive
        let mockAlarmBits = await mock.alarmBits

        let idleFrame: IdleTelemetry?
        if case .idle(let idle) = snap.coffee {
            idleFrame = idle
        } else {
            idleFrame = nil
        }
        let hasIdle = (mockCoffeeState == .ready && idleFrame != nil)
        let effectivePrep: BrewPreparation.State = mockPreheatActive
            ? (context.mockBrewPrepState == .idle ? .waitingTemp : context.mockBrewPrepState)
            : context.mockBrewPrepState
        let extractionActive = !(mockShotState == .idle || mockShotState == .endedObserved)
            || context.mockSequenceActive
        let blockingAlarm = !CoffeeAlarmPolicy.permitsNewControl(mockAlarmBits)

        return McpRawDeviceSafetySnapshot(
            nowMonotonicMs: context.nowMonoMs,
            serviceAvailable: true,
            coffeeState: mockCoffeeState,
            downlinkUnresponsive: false,
            observedFirmware: CoffeeFirmware(major: 1, minor: 1, patch: 6),
            firmwareSupported: true,
            sleepSupported: true,
            hasIdleTelemetry: hasIdle,
            lastIdleAtMs: hasIdle ? context.nowMonoMs : nil,
            idleTelemetryFresh: hasIdle,
            lastCoffeeFrame: mockCoffeeState == .ready ? snap.coffee : nil,
            lastCoffeeAtMs: mockCoffeeState == .ready ? context.nowMonoMs : nil,
            sleepStateRaw: mockCoffeeState == .ready ? (mockIsSleeping ? 1 : 0) : nil,
            alarmBits: mockCoffeeState == .ready ? mockAlarmBits : nil,
            blockingAlarm: mockCoffeeState == .ready ? blockingAlarm : false,
            shotState: mockShotState,
            sequenceActive: context.mockSequenceActive,
            manualShotActive: mockManualLever,
            pendingIdleFreshStartActive: false,
            extractionActive: extractionActive,
            brewPreparationState: effectivePrep,
            sleepWriteInProgress: false,
            anyControlWriteInFlight: false,
            machineWriteRecoveryPending: context.mockInjectedUnknown,
            restoredMachineWriteOrphan: false,
            shotRecoveryPending: false,
            restoredShotRecoveryOrphan: false,
            manualSafetyActive: false,
            anyWriteTrackerUnknown: context.mockInjectedUnknown,
            hasRawUnconfirmedMachineWrite: context.mockInjectedUnknown,
            scaleState: mockScaleConnected ? .ready : .disconnected,
            scaleTareState: context.mockTareState,
            scaleTareInFlight: context.mockTareState == .writing || context.mockTareState == .waitingZero,
            scalePreflightActive: false,
            sequenceScaleModeActive: context.mockSequenceActive && mockScaleConnected,
            targetWeightActive: context.targetWeightActive,
            autoReconnectPausedCoffee: context.autoReconnectPausedCoffee,
            autoReconnectPausedScale: context.autoReconnectPausedScale,
            sleepNowStateName: mockIsSleeping ? "ASLEEP" : "IDLE"
        )
    }

    func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    ) {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (
                    DomainReadOnlyQuery.MachineStatusSnapshot(
                        connectionStatus: "disconnected",
                        connectionState: DeviceState.disconnected.rawValue
                    ),
                    DomainReadOnlyQuery.ScaleStatusSnapshot(
                        connectionStatus: "disconnected",
                        connectionState: DeviceState.disconnected.rawValue
                    ),
                    DomainReadOnlyQuery.MachineContextSnapshot(
                        serviceBound: false,
                        connectionStatus: "disconnected",
                        connectionState: DeviceState.disconnected.rawValue
                    )
                )
            }

            let nowMs = store.currentMonotonicNowMsInternal
            let readings = store.machineHomeReadings
            let coffeeAgeMs = store.effectiveCoffeeAtMsInternal.map { max(0, nowMs - $0) }
            let observedMode: String
            var brewPressureBar: Double?
            var steamPressureBar: Double?
            var machineFlow: Double?
            var waterMl: Double?
            var machineElapsedSec: Int?

            if let frame = store.latestCoffeeFrame {
                switch frame {
                case .idle(let idle):
                    observedMode = "idle"
                    if readings.isFresh {
                        brewPressureBar = Double(idle.brewPressureTenthsBar) / 10.0
                        steamPressureBar = Double(idle.steamPressureTenthsBar) / 10.0
                    }
                case .extraction(let ext):
                    observedMode = "extraction"
                    if readings.isFresh {
                        brewPressureBar = Double(ext.pressureTenthsBar) / 10.0
                        machineFlow = Double(ext.flowTenthsMlPerSecond) / 10.0
                        waterMl = Double(ext.totalWaterTenthsMl) / 10.0
                        machineElapsedSec = ext.elapsedSeconds
                    }
                case .settings, .sleepPart:
                    observedMode = "unknown"
                }
            } else {
                observedMode = "unknown"
            }

            let sleepState: String
            let asleep: Bool?
            if let sleepRaw = store.sleepRaw {
                asleep = (sleepRaw == 1)
                sleepState = (sleepRaw == 1) ? "asleep" : "awake"
            } else {
                asleep = nil
                sleepState = "unknown"
            }

            let freshAlarmBits: UInt16? = TelemetryFreshness.isFresh(
                atMs: store.effectiveAlarmAtMsInternal,
                nowMs: nowMs
            ) ? store.latestAlarmBits : nil

            let normalizedView = OpenMcpDeviceStateNormalizer.normalizeStateless(
                store.buildCurrentMcpTelemetrySourceSnapshot().asNormalizerInput(),
                nowMonotonicMs: nowMs
            )

            let machineSnap = DomainReadOnlyQuery.MachineStatusSnapshot(
                connectionStatus: normalizedView.coffee.status.wire,
                connectionState: normalizedView.coffee.connectionState,
                telemetryAgeMs: coffeeAgeMs,
                telemetryFresh: readings.isFresh,
                observedMode: observedMode,
                brewing: store.isShotActiveOrUnsettled || store.manualShotActive,
                sleepState: sleepState,
                asleep: asleep,
                brewTemperatureC: readings.isFresh ? readings.correctedBrewTempC : nil,
                brewPressureBar: brewPressureBar,
                steamTemperatureC: readings.isFresh ? readings.steamTempC : nil,
                steamPressureBar: steamPressureBar,
                machineFlowMlPerSecond: machineFlow,
                waterMl: waterMl,
                machineElapsedSeconds: machineElapsedSec,
                activeAlarmBits: freshAlarmBits
            )

            let scaleObs = store.latestScaleObservation
            let scaleAtMs = store.effectiveScaleAtMsInternal
            let scaleAgeMs = scaleAtMs.map { max(0, nowMs - $0) }
            let scaleFresh = TelemetryFreshness.isFresh(atMs: scaleAtMs, nowMs: nowMs)
            let scaleSnap = DomainReadOnlyQuery.ScaleStatusSnapshot(
                connectionStatus: normalizedView.scale.status.wire,
                connectionState: normalizedView.scale.connectionState,
                telemetryAgeMs: scaleAgeMs,
                telemetryFresh: scaleFresh,
                weightGrams: scaleObs.map { Double($0.hundredthsGram) / 100.0 },
                flowGramsPerSecond: scaleObs?.hundredthsGramPerSecond.map { Double($0) / 100.0 },
                batteryPercent: store.latestScaleBatteryPercent
            )

            let settingsAgeMs = store.effectiveSettingsAtMsInternal.map { max(0, nowMs - $0) }
            let slots: [DomainReadOnlyQuery.PresetSlotSummary] = PresetSlots.userFacingSlots.map { slot in
                let label = (try? PresetSlots.label(slot: slot)) ?? "\(slot)"
                let curveId = store.quickSlotCurveIds[slot]
                let name = curveId.flatMap { store.resolveCurveDisplayName(for: $0) }
                let kind = DomainReadOnlyQuery.presetSlotKind(for: curveId)
                return DomainReadOnlyQuery.PresetSlotSummary(
                    slot: slot,
                    label: label,
                    curveId: curveId,
                    name: name,
                    kind: kind
                )
            }

            let contextSnap = DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: store.isBootstrapped,
                connectionStatus: normalizedView.coffee.status.wire,
                connectionState: normalizedView.coffee.connectionState,
                settings: store.latestSettings,
                settingsAgeMs: settingsAgeMs,
                weeklySleep: store.latestSleepSchedule,
                sleepUnconfigured: store.latestSettings?.sleepScheduleEnabled == false && store.latestSleepSchedule == nil,
                alarmBits: freshAlarmBits,
                presetSlots: slots
            )

            return (machineSnap, scaleSnap, contextSnap)
        }
    }

    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil }
            return store.buildCurrentMcpTelemetrySourceSnapshot()
        }
    }

    func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> {
        let store = await MainActor.run { () -> AppShellStore? in
            guard let s = box.store, s.sandbox == expectedSandbox else { return nil }
            return s
        }
        guard let store else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
        }
        return await store.disconnectCoffeeForMcpInternal()
    }

    func disconnectScaleForMcp() async -> Result<Void, McpControlError> {
        let store = await MainActor.run { () -> AppShellStore? in
            guard let s = box.store, s.sandbox == expectedSandbox else { return nil }
            return s
        }
        guard let store else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
        }
        return await store.disconnectScaleForMcpInternal()
    }

    func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> {
        let target = await MainActor.run {
            () -> (valid: Bool, mode: AppRuntimeMode, liveBridge: LiveRuntimeBridge?, mockRuntime: MockDeviceRuntime?) in
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (false, .live, nil, nil)
            }
            return (true, store.runtimeMode, store.liveBridge, store.mockRuntime)
        }
        guard target.valid else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Device service is not available."))
        }

        if target.mode == .live {
            guard let bridge = target.liveBridge else {
                return .failure(McpControlError(reason: "service_unavailable", message: "Coffee machine service is not available."))
            }
            // Mandatory second-chance verification directly on `@HoyiSessionActor` before writing BLE.
            guard await bridge.canAcceptRemoteSleepCommand() else {
                return .failure(McpControlError(
                    reason: "not_idle",
                    message: "Coffee machine no longer satisfies conservative remote sleep safety gates."
                ))
            }
            if let err = await bridge.enterSleep(cancelPreheatFirst: false, allowSilentRecoveryClear: false) {
                return .failure(McpControlError(reason: "sleep_rejected", message: err))
            }
            await MainActor.run {
                guard let store = box.store, store.sandbox == expectedSandbox else { return }
                Task { await store.refreshLiveSnapshotFromExtension() }
            }
            return .success("WRITING")
        }

        guard let mock = target.mockRuntime else {
            return .failure(McpControlError(reason: "service_unavailable", message: "Mock runtime is not available."))
        }
        if let err = await mock.sleepNow() {
            return .failure(McpControlError(reason: "sleep_rejected", message: err.rawValue))
        }
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return }
            Task { await store.refreshMockSnapshotFromExtension() }
        }
        return .success("CONFIRMED")
    }
}
