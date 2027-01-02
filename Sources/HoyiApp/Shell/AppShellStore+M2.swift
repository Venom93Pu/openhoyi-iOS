import Foundation
import HoyiBluetooth
import HoyiData
import HoyiNetwork
import HoyiPresentation
import HoyiProtocol
import HoyiSession
#if canImport(UIKit)
import UIKit
#endif

/// Countdown banner displayed for 6s after archiving a custom curve or user sequence.
struct PendingCurveDeletionBanner: Equatable, Sendable {
    let id: String
    let name: String
    let isSequence: Bool
    var remainingMs: Int64
}

/// Immutable `@MainActor` snapshot of `BeanMetadataStore` consumed by Beans & Brew Journal views.
struct BeanMetadataSnapshot: Equatable, Sendable {
    var beans: [String: BeanMetadata] = [:]
    var batches: [String: BatchMetadata] = [:]
}

extension AppShellStore {
    private static let idleTimerKey = "enabled"

    // MARK: - Unified Active Curve Queries

    var activeCurveItem: CurveLibraryItem? {
        guard let activeCurveId else { return nil }
        return allCurveLibraryItems.first { $0.id == activeCurveId }
    }

    var activeCustomCurve: CustomCurveDocument? {
        activeCurveItem?.customDocument
    }

    var activeSequenceDocument: CurveSequenceDocument? {
        activeCurveItem?.sequenceDocument
    }

    var activeCurveDisplayName: String? {
        activeCurveItem?.name ?? activeCurve?.name
    }

    var activeCurveTemperatureC: Int? {
        if let factory = activeCurveItem?.factoryCurve ?? activeCurve {
            return factory.temperatureC
        }
        if let custom = activeCurveItem?.customDocument {
            return custom.temperatureC
        }
        if let sequence = activeCurveItem?.sequenceDocument {
            return sequence.buildRuns().first?.desiredTemperatureC
        }
        return nil
    }

    func resolveActiveCurveProfile(scaleConnected: Bool? = nil, slot: Int = 7) async -> CurveProfile? {
        guard let activeCurveId else { return nil }
        let useScale = scaleConnected ?? (scaleState == .ready && latestScaleCapabilities?.eligibleForTargetWeight == true)
        if let library = curveLibrary,
           let resolved = await library.resolve(id: activeCurveId, scaleConnected: useScale, slot: slot) {
            return resolved
        }
        return activeCurveProfile(scaleConnected: useScale, slot: slot)
    }

    // MARK: - Sandbox Store Lifecycle

    func resetM2SnapshotsForSandboxSwitch() {
        customCurveStore = nil
        curveSequenceStore = nil
        curveUsageLedger = nil
        curveLibrary = nil
        customCurves = []
        userSequences = []
        presetSequences = CurveSequenceCatalog.allPresets
        allCurveLibraryItems = []
        quickSlotBindings = [:]
        pendingDeletionBanner = nil
        pendingIncomingCurveImport = nil
        curveUsageStatsById = [:]
        activeSequenceStatus = nil
        activeSequenceTerminalReason = nil
        activeShotCurveId = nil
        activeShotSlot = 7
        activeShotSequenceDoc = nil
        activeFeedbackShotId = nil
        brewFeedbackTracker = BrewFeedbackTracker()

        beanInventoryStore = nil
        beanMetadataStore = nil
        todayBeanMenuStore = nil
        beanPreparationStore = nil
        brewJournalStore = nil
        defaultBeanPreferenceStore = nil
        shotReviewAttemptsStore = nil
        aiAnalysisReportStore = nil
        beanSyncLinkStore = nil
        coffeeHubLabRoastCacheStore = nil
        coffeeHubLabRoastSnapshot = CoffeeHubLabRoastCacheSnapshot()
        beanBalances = []
        beanInventoryEvents = []
        beanMetadataSnapshot = BeanMetadataSnapshot()
        todayMenuSnapshot = TodayBeanMenuSnapshot(
            barSignature: TodayBeanMenuStore.defaultBarSignature,
            customBarSignature: nil,
            sharedShopSignature: nil,
            hiddenBatchIds: [],
            shownHoldBatchIds: []
        )
        beanPreparationState = nil
        unconfirmedDoseBanner = nil
        brewJournalEntries = [:]
        lastBeanSettlementReport = nil
        defaultBeanConfig = nil
        defaultBeanSkipNextShot = false
        dismissPendingBeanLifecycleUndo()
        defaultBeanRevision = 0
        effectiveBeanState = .none
        resolvedDefaultBadgeBatchId = nil
        beanDoseLookup = BeanCupEstimate.DoseLookup(
            journalEntries: [],
            inventoryBatches: [],
            inventoryEvents: []
        )
        beanInventoryCupSummary = nil
        beanShotOriginLookup = [:]
        shotReviewAttempts = [:]
        aiAnalysisReports = []

        appBackupEngine = nil
        pageBackgroundConfig = PageBackgroundConfig()
        brewFeedbackEnabled = false
        shotShareOptions = ShotShareOptions()
        curveShareOptions = CurveShareOptions()
        lastBackupManifest = nil
        isBackupOperationInFlight = false
        resetBrewOverrideStateForSandboxSwitch()
        resetEcoCareSnapshotsForSandboxSwitch()
        resetBaristaPresenceStateForSandboxSwitch()
    }

    func instantiateM2Stores(sandbox targetSandbox: StorageSandbox) async {
        // Single shared PendingCurveDeletionState injected into BOTH custom curve & sequence stores.
        let customStore = try? CustomCurveStore(
            sandbox: targetSandbox,
            pendingDeletionState: pendingCurveDeletionState
        )
        let sequenceStore = try? CurveSequenceStore(
            sandbox: targetSandbox,
            pendingDeletionState: pendingCurveDeletionState
        )
        let usageLedger = try? CurveUsageLedger(sandbox: targetSandbox)
        customCurveStore = customStore
        curveSequenceStore = sequenceStore
        curveUsageLedger = usageLedger

        if let catalog = factoryCurveCatalog {
            curveLibrary = CurveLibrary(
                factoryCatalog: catalog,
                customCurveStore: customStore,
                sequenceStore: sequenceStore,
                advancedPresets: AdvancedCurveCatalog.builtInDocuments(localeIsZh: language == .chinese),
                preferencesStore: preferencesStore,
                enableCustomPressureExecution: true
            )
        } else {
            curveLibrary = CurveLibrary(
                factory: [],
                customCurveStore: customStore,
                sequenceStore: sequenceStore,
                advancedPresets: AdvancedCurveCatalog.builtInDocuments(localeIsZh: language == .chinese),
                preferencesStore: preferencesStore,
                enableCustomPressureExecution: true
            )
        }

        beanInventoryStore = try? BeanInventoryStore(sandbox: targetSandbox)
        beanMetadataStore = try? BeanMetadataStore(sandbox: targetSandbox)
        todayBeanMenuStore = TodayBeanMenuStore(preferences: preferencesStore)
        beanPreparationStore = try? BeanPreparationStore(sandbox: targetSandbox)
        defaultBeanPreferenceStore = DefaultBeanPreferenceStore(preferences: preferencesStore)
        shotReviewAttemptsStore = ShotReviewAttemptsStore(sandbox: targetSandbox)
        aiAnalysisReportStore = AiAnalysisReportStore(sandbox: targetSandbox)
        beanSyncLinkStore = try? BeanSyncLinkStore(sandbox: targetSandbox)
        coffeeHubLabRoastCacheStore = try? CoffeeHubLabRoastCacheStore(sandbox: targetSandbox)
        await lanCoordinator?.engine.openMcpToolRegistry.setCoffeeHubLabRoastCache(coffeeHubLabRoastCacheStore)

        let historyForTiming = shotHistoryStore
        brewJournalStore = try? BrewJournalStore(
            sandbox: targetSandbox,
            timingEvidence: { [historyForTiming] in
                _ = historyForTiming
                return [:]
            }
        )

        appBackupEngine = AppBackupEngine(
            sandbox: targetSandbox,
            preferencesStore: preferencesStore,
            shotHistoryStore: shotHistoryStore
        )
        await instantiateBrewOverrideStores(sandbox: targetSandbox)
        await instantiateEcoCareStores(sandbox: targetSandbox)
        await instantiateBaristaPresenceStores(sandbox: targetSandbox)
    }

    func rebuildLocalizedCurveLibraryForLanguage() async {
        guard curveLibrary != nil else { return }
        let presets = AdvancedCurveCatalog.builtInDocuments(localeIsZh: language == .chinese)
        if let catalog = factoryCurveCatalog {
            curveLibrary = CurveLibrary(
                factoryCatalog: catalog,
                customCurveStore: customCurveStore,
                sequenceStore: curveSequenceStore,
                advancedPresets: presets,
                preferencesStore: preferencesStore,
                enableCustomPressureExecution: true
            )
        } else {
            curveLibrary = CurveLibrary(
                factory: [],
                customCurveStore: customCurveStore,
                sequenceStore: curveSequenceStore,
                advancedPresets: presets,
                preferencesStore: preferencesStore,
                enableCustomPressureExecution: true
            )
        }
        await refreshCurveLibrarySnapshots()
    }

    func reloadM2PreferencesAndSnapshots() async {
        // Migrate legacy `presets.active_curve_id` -> `curves.selected` one-way.
        if let library = curveLibrary,
           let selected = try? await library.selectedCurveId() {
            setActiveCurveIdInternal(selected)
        }
        await reloadM2MediaPreferences()
        await reloadBrewOverridePreferences()
        await refreshCurveLibrarySnapshots()
        await refreshBeanAndJournalSnapshots()
        await refreshAiAnalysisReports()
        await refreshEcoCareSnapshots()
        await reloadBaristaPresencePreferences()
    }

    private func reloadM2MediaPreferences() async {
        if let bgEntries = try? await preferencesStore.readEntries(group: .pageBackground),
           case .string(let rawPointer) = bgEntries[AppBackupSpec.backgroundPointerKey] {
            pageBackgroundConfig = PageBackgroundConfig.restore(rawPointer)
        }
        if let fbEntries = try? await preferencesStore.readEntries(group: .brewFeedback),
           case .bool(let enabled) = fbEntries["enabled"] {
            brewFeedbackEnabled = enabled
        }
        if let shotEntries = try? await preferencesStore.readEntries(group: .shotShareWorkbench) {
            shotShareOptions = Self.decodeShotShareOptions(shotEntries)
        }
        if let curveEntries = try? await preferencesStore.readEntries(group: .curveShareWorkbench) {
            curveShareOptions = Self.decodeCurveShareOptions(curveEntries)
        }
    }

    // MARK: - Curves & Sequences API (Task 9)

    func refreshCurveLibrarySnapshots() async {
        if let customStore = customCurveStore {
            customCurves = await customStore.list()
        } else {
            customCurves = []
        }
        if let seqStore = curveSequenceStore {
            userSequences = await seqStore.list()
        } else {
            userSequences = []
        }
        presetSequences = CurveSequenceCatalog.allPresets
        if let library = curveLibrary {
            allCurveLibraryItems = await library.items()
            // Re-resolve quick slots with clearedBindings semantics.
            var bareSlots: [Int: String] = [:]
            for (slot, raw) in quickSlotBindings {
                if let resolved = try? await PresetSlots.curveId(slot: slot, raw: raw, library: library),
                   resolved != PresetSlots.empty {
                    bareSlots[slot] = resolved
                }
            }
            setQuickSlotCurveIdsInternal(bareSlots)
        } else {
            allCurveLibraryItems = []
        }
        if let ledger = curveUsageLedger {
            var statsMap: [String: CurveUsageStats] = [:]
            for entry in await ledger.allEntries() {
                if statsMap[entry.curveId] == nil {
                    statsMap[entry.curveId] = await ledger.stats(curveId: entry.curveId)
                }
            }
            curveUsageStatsById = statsMap
        } else {
            curveUsageStatsById = [:]
        }
    }

    private var canClearLiveCustomAuthorization: Bool {
        !isShotActiveOrUnsettled && !isStartingExtraction && activeSequenceStatus == nil
    }

    func selectCurve(id: String) async {
        let validFactory = factoryCurveCatalog?.curve(id: id) != nil
        let validLibrary = allCurveLibraryItems.contains { $0.id == id }
        let validAdvancedPreset = AdvancedCurveCatalog.template(for: id) != nil
        guard validFactory || validLibrary || validAdvancedPreset else { return }
        if id != oneShotBrewOverride?.curveId {
            oneShotBrewOverride = nil
        }
        setActiveCurveIdInternal(id)
        if !activeAdvancedRequiresScale {
            advancedScaleDisconnectAlertActive = false
        }
        if let library = curveLibrary {
            do {
                try await library.selectCurve(id: id)
            } catch {
                statusBannerMessage = error.localizedDescription
            }
        }
        if runtimeMode == .live, let bridge = liveBridge, canClearLiveCustomAuthorization {
            // Clear stale single-curve custom authorization whenever selection changes.
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
        syncIslandState()
    }

    func bindQuickSlot(_ slot: Int, toCurveId curveId: String?) async {
        guard PresetSlots.persistedSlots.contains(slot) else { return }
        var nextBindings = quickSlotBindings
        var nextBare = quickSlotCurveIds
        if let curveId, !curveId.isEmpty, curveId != PresetSlots.empty {
            let exists = factoryCurveCatalog?.curve(id: curveId) != nil
                || allCurveLibraryItems.contains { $0.id == curveId }
            guard exists else { return }
            nextBindings[slot] = PresetSlots.bind(id: curveId)
            nextBare[slot] = curveId
        } else {
            nextBindings[slot] = PresetSlots.empty
            nextBare.removeValue(forKey: slot)
        }
        quickSlotBindings = nextBindings
        setQuickSlotCurveIdsInternal(nextBare)
        await persistPresetSelections()
    }

    func saveCustomCurve(_ document: CustomCurveDocument, expected: CustomCurveDocument? = nil) async throws {
        guard let store = customCurveStore else {
            throw CustomCurveStoreError.persistenceFailed("CustomCurveStore unavailable")
        }
        try await store.save(document, expected: expected)
        if runtimeMode == .live, let bridge = liveBridge, canClearLiveCustomAuthorization {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
        await refreshCurveLibrarySnapshots()
    }

    func saveCustomCurveCopy(_ document: CustomCurveDocument) async throws -> CustomCurveDocument {
        guard let store = customCurveStore else {
            throw CustomCurveStoreError.persistenceFailed("CustomCurveStore unavailable")
        }
        let saved = try await store.saveCopy(document)
        await refreshCurveLibrarySnapshots()
        return saved
    }

    @discardableResult
    func deleteCustomCurve(
        id: String,
        expected: CustomCurveDocument? = nil
    ) async throws -> CustomCurveStore.Deletion {
        guard let store = customCurveStore else {
            throw CustomCurveStoreError.persistenceFailed("CustomCurveStore unavailable")
        }
        let isBusy = isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == id || activeCurveId == id || activeShotSequenceDoc?.id == id))
        let deletion = try await store.delete(
            id: id,
            bindings: quickSlotBindings,
            expected: expected,
            permitted: { !isBusy }
        )
        if runtimeMode == .live, let bridge = liveBridge, canClearLiveCustomAuthorization {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
        if activeCurveId == id {
            let fallbackId = factoryCurveCatalog?.curves.first?.id
            setActiveCurveIdInternal(fallbackId)
            if let fallbackId, let library = curveLibrary {
                try? await library.selectCurve(id: fallbackId)
            }
        }
        await refreshCurveLibrarySnapshots()
        startPendingDeletionCountdown(
            id: deletion.document.id,
            name: deletion.document.name,
            isSequence: false
        )
        return deletion
    }

    func saveUserSequence(_ document: CurveSequenceDocument, expected: CurveSequenceDocument? = nil) async throws {
        guard let store = curveSequenceStore else {
            throw CurveSequenceStoreError.persistenceFailed("CurveSequenceStore unavailable")
        }
        try await store.save(document, expected: expected)
        if runtimeMode == .live, let bridge = liveBridge, canClearLiveCustomAuthorization {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
        await refreshCurveLibrarySnapshots()
    }

    func saveUserSequenceCopy(_ document: CurveSequenceDocument) async throws -> CurveSequenceDocument {
        guard let store = curveSequenceStore else {
            throw CurveSequenceStoreError.persistenceFailed("CurveSequenceStore unavailable")
        }
        let saved = try await store.saveCopy(document)
        await refreshCurveLibrarySnapshots()
        return saved
    }

    @discardableResult
    func deleteUserSequence(
        id: String,
        expected: CurveSequenceDocument? = nil
    ) async throws -> CurveSequenceStore.Deletion {
        guard let store = curveSequenceStore else {
            throw CurveSequenceStoreError.persistenceFailed("CurveSequenceStore unavailable")
        }
        let isBusy = isStartingExtraction
            || ((isShotActiveOrUnsettled || activeSequenceStatus != nil)
                && (activeShotCurveId == id || activeCurveId == id || activeShotSequenceDoc?.id == id))
        let deletion = try await store.delete(
            id: id,
            bindings: quickSlotBindings,
            expected: expected,
            permitted: { !isBusy }
        )
        if runtimeMode == .live, let bridge = liveBridge, canClearLiveCustomAuthorization {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
        if activeCurveId == id {
            let fallbackId = factoryCurveCatalog?.curves.first?.id
            setActiveCurveIdInternal(fallbackId)
            if let fallbackId, let library = curveLibrary {
                try? await library.selectCurve(id: fallbackId)
            }
        }
        await refreshCurveLibrarySnapshots()
        startPendingDeletionCountdown(
            id: deletion.document.id,
            name: deletion.document.name,
            isSequence: true
        )
        return deletion
    }

    @discardableResult
    func undoPendingCurveDeletion() async throws -> Bool {
        let restored: Bool
        if pendingCurveDeletionState.activeCurve() != nil, let store = customCurveStore {
            restored = try await store.undoPending()
        } else if pendingCurveDeletionState.activeSequence() != nil, let store = curveSequenceStore {
            restored = try await store.undoPending()
        } else {
            restored = false
        }
        stopPendingDeletionCountdown()
        pendingDeletionBanner = nil
        if restored {
            await refreshCurveLibrarySnapshots()
        }
        return restored
    }

    func dismissPendingDeletionBanner() {
        stopPendingDeletionCountdown()
        pendingDeletionBanner = nil
        pendingCurveDeletionState.clear()
    }

    func stopPendingDeletionCountdown() {
        pendingDeletionCountdownTask?.cancel()
        pendingDeletionCountdownTask = nil
    }

    private func startPendingDeletionCountdown(id: String, name: String, isSequence: Bool) {
        stopPendingDeletionCountdown()
        let initialRemaining = pendingCurveDeletionState.remainingMs() ?? PendingCurveDeletionState.defaultTimeoutMs
        pendingDeletionBanner = PendingCurveDeletionBanner(
            id: id,
            name: name,
            isSequence: isSequence,
            remainingMs: max(0, initialRemaining)
        )
        pendingDeletionCountdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self else { break }
                guard let remaining = self.pendingCurveDeletionState.remainingMs(), remaining > 0 else {
                    self.pendingDeletionBanner = nil
                    break
                }
                self.pendingDeletionBanner = PendingCurveDeletionBanner(
                    id: id,
                    name: name,
                    isSequence: isSequence,
                    remainingMs: remaining
                )
            }
        }
    }

    // MARK: - Curve Share, xBloom Import & Deep-Link Routing

    func importCurveText(_ raw: String) throws -> CurveImportRoute {
        try CurveImportRouter.decodeLocal(raw)
    }

    func importXBloomLink(_ raw: String) async throws -> XBloomMappedImport {
        try await xBloomImporter.importFromLink(raw)
    }

    @discardableResult
    func saveImportedCurveShare(_ share: DecodedCurveShare, asCopy: Bool) async throws -> CurveLibraryItem {
        switch share {
        case .singleCurve(let doc):
            guard let store = customCurveStore else {
                throw CustomCurveStoreError.persistenceFailed("CustomCurveStore unavailable")
            }
            let saved: CustomCurveDocument
            if asCopy {
                saved = try await store.saveCopy(doc)
            } else {
                let result = try await store.importDocument(doc)
                if result.status == .conflict {
                    throw CustomCurveStoreError.duplicateId(doc.id)
                }
                saved = result.document
            }
            await refreshCurveLibrarySnapshots()
            return CurveLibraryItem(
                id: saved.id,
                name: saved.name,
                category: saved.category ?? "local-draft",
                details: "",
                controlProfile: nil,
                customDocument: saved
            )
        case .sequence(let seq):
            guard let store = curveSequenceStore else {
                throw CurveSequenceStoreError.persistenceFailed("CurveSequenceStore unavailable")
            }
            let saved: CurveSequenceDocument
            if asCopy {
                saved = try await store.saveCopy(seq)
            } else {
                let result = try await store.importDocument(seq)
                if result.status == .conflict {
                    throw CurveSequenceStoreError.sequenceChanged(seq.id)
                }
                saved = result.document
            }
            await refreshCurveLibrarySnapshots()
            return CurveLibraryItem(
                id: saved.id,
                name: saved.name,
                category: CurveSequenceStore.categoryKey,
                details: "",
                controlProfile: nil,
                sequenceDocument: saved
            )
        }
    }

    func clearPendingIncomingCurveImport() {
        pendingIncomingCurveImport = nil
    }

    /// Routes `openhoyi://brew?beanId=<id>` (idle-only bean preselection, NEVER auto-starts pump),
    /// `openhoyi://curve...`, `https://boolean93.github.io/openhoyi/curve/#...`, and official xBloom links.
    /// Explicitly handles LAN pairing QR URIs (`openhoyi://sync-pair?...`, `openhoyi://mcp-pair?...`) so they
    /// never pollute `pendingIncomingCurveImport`.
    func handleIncomingURL(_ url: URL) {
        let raw = url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        if LanEcosystemCoordinator.isLanPairingDeepLink(rawURL: raw) {
            if let payload = SyncPairingQRCodec.decode(raw) {
                presentLanFullSyncPairing(prefill: payload)
            } else if let camPayload = ShotCameraPairingQRCodec.decode(raw) {
                pendingShotCameraPairPayload = camPayload
            }
            return
        }

        // Same-device CoffeeHub deep link: `openhoyi://brew?beanId=<lotOrBeanId>`
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           components.scheme?.lowercased() == "openhoyi",
           components.host?.lowercased() == "brew" {
            let rawBeanId = components.queryItems?
                .first(where: { $0.name.caseInsensitiveCompare("beanId") == .orderedSame })?
                .value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let targetId = rawBeanId, !targetId.isEmpty else { return }
            handleIncomingBrewBeanDeepLink(targetId: targetId)
            return
        }

        let lower = raw.lowercased()
        let isOpenHoyiDeepLink = lower.hasPrefix("openhoyi://curve")
            || lower.hasPrefix(CurveShareCodec.pagesBaseUrl.lowercased())
        let isXBloomURL = XBloomLinkParser.parse(raw) != nil
        guard isOpenHoyiDeepLink || isXBloomURL else { return }

        pendingIncomingCurveImport = raw
        if !isNavigationLocked {
            selectDestination(.curves)
        }
    }

    /// Safely preselects a synced bean/batch from `openhoyi://brew?beanId=<id>` and navigates to
    /// the Home/Control screen ONLY when idle. Strictly refuses to interrupt active extraction,
    /// unlock navigation, or trigger any hardware command (pump/preheat/BLE write).
    private func handleIncomingBrewBeanDeepLink(targetId: String) {
        guard !isNavigationLocked,
              !isShotActiveOrUnsettled,
              !isStartingOrStopping,
              !manualShotActive,
              !rightLeverAutoActive else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }

        let matchedBalance = resolveActiveBeanBalanceForDeepLink(targetId: targetId)
        guard let balance = matchedBalance else {
            statusBannerMessage = strings.bi(
                "未找到对应的在库咖啡豆，请先同步豆仓。",
                "Matching active bean not found. Please sync your bean inventory first."
            )
            return
        }

        let customName = beanMetadataSnapshot.beans[balance.batch.bean.id]?.displayName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedName = customName.isEmpty ? balance.batch.bean.name : customName
        let beanId = balance.batch.bean.id
        let batchId = balance.batch.id

        Task { @MainActor [weak self] in
            guard let self else { return }
            guard !self.isNavigationLocked,
                  !self.isShotActiveOrUnsettled,
                  !self.isStartingOrStopping,
                  !self.manualShotActive,
                  !self.rightLeverAutoActive else {
                self.statusBannerMessage = self.strings("extraction_nav_locked_toast")
                return
            }
            try? await self.setDefaultBean(beanId: beanId, preferredBatchId: batchId)
            guard !self.isNavigationLocked, !self.isShotActiveOrUnsettled else { return }
            self.selectDestination(.brew)
            self.statusBannerMessage = self.strings.bi(
                "已预选咖啡豆：\(resolvedName)",
                "Preselected bean: \(resolvedName)"
            )
        }
    }

    private func resolveActiveBeanBalanceForDeepLink(targetId: String) -> BatchBalance? {
        func isEligible(_ balance: BatchBalance) -> Bool {
            let meta = beanMetadataSnapshot.batches[balance.batch.id]
            if meta?.deleted == true || meta?.archived == true { return false }
            let status = BeanMetadataStore.effectiveStorageStatus(meta)
            return status.caseInsensitiveCompare(BeanMetadataStore.statusDone) != .orderedSame
        }

        if let exactBatch = beanBalances.first(where: { $0.batch.id == targetId && isEligible($0) }) {
            return exactBatch
        }
        if let byBeanId = beanBalances.first(where: { $0.batch.bean.id == targetId && isEligible($0) }) {
            return byBeanId
        }
        if let syncedBeanId = coffeeHubLabRoastSnapshot.lotsByBatchId[targetId]?.openHoyiBeanId,
           !syncedBeanId.isEmpty,
           let byLinkedBean = beanBalances.first(where: { $0.batch.bean.id == syncedBeanId && isEligible($0) }) {
            return byLinkedBean
        }
        return nil
    }

    // MARK: - Authorization & Multi-Stage Sequence Pour (Mock + Live)

    func authorizeBridgeForCurveIfNeeded(
        bridge: LiveRuntimeBridge,
        item: CurveLibraryItem,
        profile: CurveProfile
    ) async {
        guard let library = curveLibrary else {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
            return
        }
        if item.customDocument != nil || activeOneShotOverrideForCurrentCurve != nil {
            var pressureAllowed: Set<StartParameters> = []
            var curveAllowed: Set<StartParameters> = []
            if activeOneShotOverrideForCurrentCurve != nil {
                if CustomPressureStartPolicy.permits(profile.parameters) {
                    pressureAllowed.insert(profile.parameters)
                }
                if CustomCurveStartPolicy.permits(profile.parameters) {
                    curveAllowed.insert(profile.parameters)
                }
            } else {
                if await library.permitsCustomPressureStart(selectedId: item.id, parameters: profile.parameters) {
                    pressureAllowed.insert(profile.parameters)
                }
                if await library.permitsCustomStart(selectedId: item.id, parameters: profile.parameters) {
                    curveAllowed.insert(profile.parameters)
                }
            }
            await bridge.authorizeCustomStart(
                curveId: item.id,
                pressureParameters: pressureAllowed,
                curveParameters: curveAllowed
            )
        } else {
            await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
        }
    }

    func startSequencePour(
        _ explicitDocument: CurveSequenceDocument? = nil,
        totalTargetHundredthsGram: Int? = nil
    ) async {
        guard !isStartingOrStopping else { return }
        if explicitDocument == nil {
            if let block = startBlockReason {
                statusBannerMessage = block
                return
            }
        } else {
            if isUnknownOutcomeActive {
                statusBannerMessage = strings("island_unknown_pop_title")
                return
            }
            if let alarm = primaryBlockingAlarm {
                let desc = language == .chinese ? alarm.localizedMessage : alarm.message
                statusBannerMessage = strings.format("alarm_start_block", alarm.code, desc)
                return
            }
            if coffeeState != .ready {
                statusBannerMessage = strings("task_shell_machine_unavailable")
                return
            }
            if sleepRaw == 1 {
                statusBannerMessage = strings("task_shell_machine_asleep")
                return
            }
            if controlUnresponsive {
                statusBannerMessage = strings("extraction_start_blocked_downlink_unresponsive")
                return
            }
            if isShotActiveOrUnsettled {
                statusBannerMessage = strings("extraction_nav_locked_toast")
                return
            }
        }
        guard let document = explicitDocument ?? activeSequenceDocument else {
            statusBannerMessage = strings("home_curve_missing")
            return
        }
        do {
            try document.validate()
        } catch {
            statusBannerMessage = error.localizedDescription
            return
        }
        let runs = document.buildRuns()
        guard (2...20).contains(runs.count) else {
            statusBannerMessage = strings("home_curve_missing")
            return
        }

        let scaleEligible = scaleState == .ready && latestScaleCapabilities?.eligibleForTargetWeight == true
        let resolvedTarget = scaleEligible ? (totalTargetHundredthsGram ?? document.targetHundredthsGram) : 0
        let startWallMs = wallNowMsInternal()
        let startMonoMs = monotonicNowMsInternal()

        setStartingExtractionInternal(true)
        setEmergencyStopRequestedDuringStartInternal(false)
        bumpLiveSnapshotEpochInternal()
        defer {
            setStartingExtractionInternal(false)
            setEmergencyStopRequestedDuringStartInternal(false)
            syncIslandState()
            syncIdleTimer()
        }

        if runtimeMode == .mock, let mock = mockRuntime {
            await runMockSequencePour(
                mock: mock,
                document: document,
                runs: runs,
                scaleMode: scaleEligible && resolvedTarget > 0,
                totalTargetHundredthsGram: resolvedTarget,
                startWallMs: startWallMs,
                startMonoMs: startMonoMs
            )
            return
        }

        if runtimeMode == .live, let bridge = liveBridge {
            guard let library = curveLibrary else {
                statusBannerMessage = strings("home_curve_missing")
                return
            }
            // Validate every planned run against CurveLibrary before authorizing live BLE dispatch (待真机验收).
            var pressureAllowed: Set<StartParameters> = []
            var curveAllowed: Set<StartParameters> = []
            for run in runs {
                let p = run.parameters
                if await library.permitsCustomPressureStart(selectedId: document.id, parameters: p) {
                    pressureAllowed.insert(p)
                }
                if await library.permitsCustomStart(selectedId: document.id, parameters: p) {
                    curveAllowed.insert(p)
                }
            }
            guard ownsLiveBridgeInternal(bridge) else { return }
            if isEmergencyStopRequestedDuringStartInternal {
                return
            }
            guard runs.allSatisfy({ pressureAllowed.contains($0.parameters) || curveAllowed.contains($0.parameters) }) else {
                statusBannerMessage = strings.bi("当前序列暂不支持直接启动", "Selected sequence cannot be started directly")
                return
            }

            let history = shotHistoryStore
            var createdShotId: String?
            if let history {
                do {
                    createdShotId = try await history.begin(curveId: document.id, atMs: startWallMs, slot: 7)
                } catch {
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    statusBannerMessage = error.localizedDescription
                    return
                }
                guard ownsLiveBridgeInternal(bridge) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                    return
                }
            }
            if isEmergencyStopRequestedDuringStartInternal {
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: wallNowMsInternal())
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridgeInternal(bridge) else { return }
                bumpLiveSnapshotEpochInternal()
                await refreshLiveSnapshotFromExtension()
                return
            }
            await bridge.authorizeCustomStart(
                curveId: document.id,
                pressureParameters: pressureAllowed,
                curveParameters: curveAllowed
            )
            guard ownsLiveBridgeInternal(bridge) else {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                }
                return
            }
            if isEmergencyStopRequestedDuringStartInternal {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: wallNowMsInternal())
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridgeInternal(bridge) else { return }
                bumpLiveSnapshotEpochInternal()
                await refreshLiveSnapshotFromExtension()
                return
            }
            let err = await bridge.startSequence(
                document: document,
                shotId: createdShotId ?? UUID().uuidString.lowercased(),
                totalTargetHundredthsGram: resolvedTarget,
                scaleMode: scaleEligible && resolvedTarget > 0
            )
            guard ownsLiveBridgeInternal(bridge) else {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    if let err {
                        try? await history.markNotStarted(id: createdShotId, reason: err, atMs: wallNowMsInternal())
                    } else {
                        try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                }
                return
            }
            if let err {
                await bridge.authorizeCustomStart(curveId: nil, pressureParameters: [], curveParameters: [])
                if let history, let createdShotId {
                    try? await history.markNotStarted(id: createdShotId, reason: err, atMs: wallNowMsInternal())
                    guard ownsLiveBridgeInternal(bridge) else { return }
                    await refreshHistory()
                }
                guard ownsLiveBridgeInternal(bridge) else { return }
                statusBannerMessage = localizedBridgeError(err)
                bumpLiveSnapshotEpochInternal()
                await refreshLiveSnapshotFromExtension()
                return
            }
            setLiveShotPointsInternal([])
            activeShotCurveId = document.id
            activeShotSlot = 7
            activeShotIsPassive = false
            activeShotPassiveRightLever = false
            activeShotSequenceDoc = document
            setActiveShotMetadataInternal(
                shotId: createdShotId,
                startWallMs: startWallMs,
                startMonoMs: startMonoMs,
                elapsedMs: 0,
                observedRunning: false
            )
            setLastStopReasonTextInternal(nil)
            if isEmergencyStopRequestedDuringStartInternal {
                setShotStateInternal(.stopRequested)
                await bridge.stopSequence(reason: strings("extraction_stop_manual"))
                guard ownsLiveBridgeInternal(bridge) else { return }
            } else {
                setShotStateInternal(.running)
                if let createdShotId {
                    let sequenceItem = CurveLibraryItem(
                        id: document.id,
                        name: document.name,
                        category: CurveSequenceStore.categoryKey,
                        details: "",
                        controlProfile: nil,
                        sequenceDocument: document
                    )
                    await claimAndBeginFeedbackOnShotStart(shotId: createdShotId, curveItem: sequenceItem, slot: 8)
                    guard ownsLiveBridgeInternal(bridge) else { return }
                }
            }
            bumpLiveSnapshotEpochInternal()
            await refreshLiveSnapshotFromExtension()
            return
        }

        statusBannerMessage = strings("task_shell_machine_unavailable")
    }

    func stopMockSequenceTask() {
        mockSequenceStopRequested = true
        mockSequenceTask?.cancel()
        mockSequenceTask = nil
        mockSequenceController = nil
    }

    private func resetAbortedMockSequenceState() {
        if let abortedId = activeShotId {
            notifyShotCameraAbortedBeforeStart(shotId: abortedId)
        }
        mockSequenceController = nil
        mockSequenceTask = nil
        mockSequenceStopRequested = false
        mockSequenceStopReason = StopReason.manual.rawValue
        activeSequenceStatus = nil
        activeSequenceTerminalReason = nil
        activeShotCurveId = nil
        activeShotSlot = 7
        activeShotSequenceDoc = nil
        activeFeedbackShotId = nil
        brewFeedbackTracker = BrewFeedbackTracker()
        resetAcousticRadarTrackingState()
        setLiveShotPointsInternal([])
        setActiveShotMetadataInternal(
            shotId: nil,
            startWallMs: nil,
            startMonoMs: nil,
            elapsedMs: 0,
            observedRunning: false
        )
        setLastStopReasonTextInternal(nil)
        setShotStateInternal(.idle)
    }

    private func runMockSequencePour(
        mock: MockDeviceRuntime,
        document: CurveSequenceDocument,
        runs: [CurveSequenceDocument.PlannedRun],
        scaleMode: Bool,
        totalTargetHundredthsGram: Int,
        startWallMs: Int64,
        startMonoMs: Int64
    ) async {
        stopMockSequenceTask()
        var createdShotId: String?
        if let history = shotHistoryStore {
            do {
                createdShotId = try await history.begin(curveId: document.id, atMs: startWallMs, slot: 7)
                guard ownsMockRuntimeInternal(mock) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                    return
                }
                _ = try await history.observeRunning()
                guard ownsMockRuntimeInternal(mock) else {
                    if let createdShotId {
                        try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
                    }
                    return
                }
            } catch {
                guard ownsMockRuntimeInternal(mock) else { return }
                statusBannerMessage = error.localizedDescription
                return
            }
        }
        if isEmergencyStopRequestedDuringStartInternal {
            if let history = shotHistoryStore, let createdShotId {
                try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: wallNowMsInternal())
                guard ownsMockRuntimeInternal(mock) else { return }
                await refreshHistory()
            }
            return
        }

        let shotId = createdShotId ?? UUID().uuidString.lowercased()
        let controller: SequenceExecutionController
        do {
            controller = try SequenceExecutionController(
                document: document,
                runs: runs,
                shotId: shotId,
                scaleMode: scaleMode,
                totalTargetHundredthsGram: totalTargetHundredthsGram,
                startedAtMs: startMonoMs
            )
        } catch {
            if let history = shotHistoryStore, let createdShotId {
                try? await history.markNotStarted(id: createdShotId, reason: error.localizedDescription, atMs: wallNowMsInternal())
                guard ownsMockRuntimeInternal(mock) else { return }
                await refreshHistory()
            }
            statusBannerMessage = error.localizedDescription
            return
        }

        mockSequenceController = controller
        mockSequenceStopRequested = false
        mockSequenceStopReason = StopReason.manual.rawValue
        activeSequenceTerminalReason = nil
        activeShotCurveId = document.id
        activeShotSlot = 7
        activeShotIsPassive = false
        activeShotPassiveRightLever = false
        activeShotSequenceDoc = document
        setLiveShotPointsInternal([])
        setActiveShotMetadataInternal(
            shotId: createdShotId,
            startWallMs: startWallMs,
            startMonoMs: startMonoMs,
            elapsedMs: 0,
            observedRunning: true
        )
        setLastStopReasonTextInternal(nil)
        setReconnectedNoticeInternal(false)
        setShotStateInternal(.running)
        if let createdShotId {
            await claimAndBeginFeedbackOnShotStart(
                shotId: createdShotId,
                curveItem: CurveLibraryItem(id: document.id, name: document.name, category: CurveSequenceStore.categoryKey, details: "", controlProfile: nil, sequenceDocument: document),
                slot: 8
            )
        }
        guard ownsMockRuntimeInternal(mock) else {
            resetAbortedMockSequenceState()
            if let history = shotHistoryStore, let createdShotId {
                try? await history.markNotStarted(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
            }
            return
        }
        if isEmergencyStopRequestedDuringStartInternal {
            if let createdShotId {
                await cleanupAbandonedShotBeanClaim(shotId: createdShotId)
                guard ownsMockRuntimeInternal(mock) else { return }
            }
            if let history = shotHistoryStore, let createdShotId {
                try? await history.markNotStarted(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: wallNowMsInternal())
                guard ownsMockRuntimeInternal(mock) else { return }
                await refreshHistory()
                guard ownsMockRuntimeInternal(mock) else { return }
            }
            resetAbortedMockSequenceState()
            await refreshMockSnapshotFromExtension()
            syncIslandState()
            return
        }
        await mock.startSequencePour(now: startMonoMs, parameters: runs[0].parameters, firstPour: true)
        guard ownsMockRuntimeInternal(mock) else {
            await mock.stop()
            await mock.endSequenceMode()
            resetAbortedMockSequenceState()
            if let history = shotHistoryStore, let createdShotId {
                try? await history.abandon(id: createdShotId, reason: "mode switched", atMs: wallNowMsInternal())
            }
            return
        }
        if isEmergencyStopRequestedDuringStartInternal {
            await mock.stop()
            await mock.endSequenceMode()
            if let createdShotId {
                await cleanupAbandonedShotBeanClaim(shotId: createdShotId)
                guard ownsMockRuntimeInternal(mock) else { return }
            }
            if let history = shotHistoryStore, let createdShotId {
                try? await history.abandon(id: createdShotId, reason: strings("extraction_stop_manual"), atMs: wallNowMsInternal())
                guard ownsMockRuntimeInternal(mock) else { return }
                await refreshHistory()
                guard ownsMockRuntimeInternal(mock) else { return }
            }
            resetAbortedMockSequenceState()
            await refreshMockSnapshotFromExtension()
            syncIslandState()
            return
        }
        activeSequenceStatus = await controller.liveStatus(nowMs: startMonoMs)
        guard ownsMockRuntimeInternal(mock) else { return }
        syncIslandState()
        syncIdleTimer()

        mockSequenceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            while !Task.isCancelled && self.ownsMockRuntimeInternal(mock) {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, self.ownsMockRuntimeInternal(mock) else { break }

                let now = self.monotonicNowMsInternal()
                let snap = await mock.sample(now: now)
                let underlying = await mock.shotState
                guard self.ownsMockRuntimeInternal(mock) else { break }

                if self.mockSequenceStopRequested {
                    let needsStop = await controller.requestStop(reason: self.mockSequenceStopReason)
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    self.mockSequenceStopRequested = false
                    if needsStop {
                        await mock.stop()
                        guard self.ownsMockRuntimeInternal(mock) else { break }
                    }
                }

                // Honor simulated blocking alarm inside Mock sequence immediately.
                if let bits = snap.alarmBits, !CoffeeAlarmPolicy.permitsNewControl(bits) {
                    let needsStop = await controller.requestStop(reason: "alarm")
                    guard self.ownsMockRuntimeInternal(mock) else { break }
                    if needsStop {
                        await mock.stop()
                        guard self.ownsMockRuntimeInternal(mock) else { break }
                    }
                }

                let compTenths = snap.settings?.brewCompensationTenthsC ?? 0
                if let frame = snap.coffee {
                    switch frame {
                    case .extraction(let ext):
                        let projected = await controller.projectExtractionFrame(ext, nowMs: now)
                        guard self.ownsMockRuntimeInternal(mock) else { return }
                        let elapsed = max(0, now - startMonoMs)
                        self.appendProjectedSequenceShotPointInternal(
                            rawElapsedMs: elapsed,
                            frame: projected,
                            brewing: projected.valveOpen && !projected.brewWait,
                            observation: snap.scaleObservation,
                            scaleReady: snap.scaleState == .ready,
                            scaleEpoch: snap.scaleEpoch,
                            confirmedBeverageHundredthsGram: snap.confirmedBeverageHundredthsGram,
                            nowMonoMs: now,
                            compensationTenths: compTenths
                        )
                        if let fbId = self.activeFeedbackShotId {
                            self.brewFeedbackTracker.observe(shotId: fbId, frame: projected, atElapsedMs: self.activeShotElapsedMs)
                        }
                    case .idle(let idle):
                        if let restFrame = await controller.projectRestFrame(idle, nowMs: now) {
                            guard self.ownsMockRuntimeInternal(mock) else { return }
                            let elapsed = max(0, now - startMonoMs)
                            self.appendProjectedSequenceShotPointInternal(
                                rawElapsedMs: elapsed,
                                frame: restFrame,
                                brewing: false,
                                observation: snap.scaleObservation,
                                scaleReady: snap.scaleState == .ready,
                                scaleEpoch: snap.scaleEpoch,
                                confirmedBeverageHundredthsGram: snap.confirmedBeverageHundredthsGram,
                                nowMonoMs: now,
                                compensationTenths: compTenths
                            )
                        }
                    default:
                        break
                    }
                }

                await controller.onUnderlyingState(underlying, nowMs: now)
                guard self.ownsMockRuntimeInternal(mock) else { return }
                if await controller.phase == .resting {
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    let action = await controller.evaluateRestTick(
                        nowMs: now,
                        coffeeReady: snap.coffeeState == .ready,
                        studioMode: false,
                        correctedHundredthsC: self.correctedTempHundredthsC,
                        boilerHeatingEnabled: snap.settings?.brewHeating,
                        firmwareInteger: snap.settings?.firmwareInteger
                    )
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    switch action {
                    case .keepWaiting:
                        break
                    case .abortFailed(let reason):
                        self.activeSequenceTerminalReason = reason
                    case .dispatchNextRun(let run, let effectiveParameters, _):
                        await mock.startSequencePour(now: now, parameters: effectiveParameters, firstPour: false)
                        guard self.ownsMockRuntimeInternal(mock) else { return }
                        _ = await controller.markNextRunDispatched(runIndex: run.index, nowMs: now)
                        guard self.ownsMockRuntimeInternal(mock) else { return }
                    }
                }

                let phase = await controller.phase
                guard self.ownsMockRuntimeInternal(mock) else { return }
                switch phase {
                case .pouring, .resting, .stopping:
                    self.activeSequenceStatus = await controller.liveStatus(nowMs: now)
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    self.setShotStateInternal(phase == .stopping ? .stopRequested : .running)
                case .endedObserved, .abortedIdle, .outcomeUnknown:
                    let terminal = await controller.terminalReason
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    await mock.endSequenceMode()
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    self.activeSequenceTerminalReason = terminal
                    self.activeSequenceStatus = nil
                    self.mockSequenceController = nil
                    self.mockSequenceTask = nil
                    let finalStatus: ShotStatus = (phase == .outcomeUnknown) ? .unknown : (phase == .abortedIdle ? .notStarted : .ended)
                    self.setShotStateInternal(phase == .outcomeUnknown ? .outcomeUnknown : (phase == .abortedIdle ? .idle : .endedObserved))
                    self.setLastStopReasonTextInternal(terminal)
                    await self.finalizeActiveShotFromExtension(status: finalStatus, reason: terminal)
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    await self.refreshMockSnapshotFromExtension()
                    guard self.ownsMockRuntimeInternal(mock) else { return }
                    self.syncIslandState()
                    self.syncIdleTimer()
                    return
                }
                self.syncIslandState()
                self.syncIdleTimer()
            }
        }
    }

    // MARK: - Beans, Default Bean, Cup Estimates & Brew Journal API (Task 10 + M5a)

    func refreshBeanAndJournalSnapshots() async {
        if let meta = beanMetadataStore {
            beanMetadataSnapshot = BeanMetadataSnapshot(
                beans: await meta.all(),
                batches: await meta.allBatches()
            )
        } else {
            beanMetadataSnapshot = BeanMetadataSnapshot()
        }
        if let labStore = coffeeHubLabRoastCacheStore {
            try? await labStore.reloadFromDisk()
            coffeeHubLabRoastSnapshot = await labStore.snapshot()
        } else {
            coffeeHubLabRoastSnapshot = CoffeeHubLabRoastCacheSnapshot()
        }
        if let inventory = beanInventoryStore {
            let allBatches = await inventory.batches()
            beanBalances = allBatches.filter { beanMetadataSnapshot.batches[$0.batch.id]?.deleted != true }
            beanInventoryEvents = await inventory.events()
        } else {
            beanBalances = []
            beanInventoryEvents = []
        }
        if let menu = todayBeanMenuStore, let snap = try? await menu.snapshot() {
            todayMenuSnapshot = snap
        }
        if let prep = beanPreparationStore {
            beanPreparationState = await prep.current()
            unconfirmedDoseBanner = await prep.unconfirmedDoseForIsland(active: isShotActiveOrUnsettled || manualShotActive)
        } else {
            beanPreparationState = nil
            unconfirmedDoseBanner = nil
        }
        if let journal = brewJournalStore {
            var map: [String: BrewJournalEntry] = [:]
            for entry in await journal.entries() {
                map[entry.observation.id] = entry
            }
            brewJournalEntries = map
        } else {
            brewJournalEntries = [:]
        }

        let journalList = Array(brewJournalEntries.values)
        beanDoseLookup = BeanCupEstimate.DoseLookup(
            journalEntries: journalList,
            inventoryBatches: beanBalances,
            inventoryEvents: beanInventoryEvents
        )
        let metaBeans = beanMetadataSnapshot.beans
        let metaBatches = beanMetadataSnapshot.batches
        let activeInventoryBatches = beanBalances.filter { balance in
            let batchMeta = metaBatches[balance.batch.id]
            let status = BeanMetadataStore.effectiveStorageStatus(batchMeta)
            let disabled = batchMeta?.archived == true
                || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
                || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
            return !disabled && balance.balanceMg > 0
        }
        beanInventoryCupSummary = BeanCupEstimate.summarizeInventoryCups(
            batches: activeInventoryBatches,
            metadataForBean: { metaBeans[$0] },
            lookup: beanDoseLookup
        )
        beanShotOriginLookup = BeanLedgerReasonFormatter.buildLookupMap(
            historyEntries: historyEntries,
            journalEntries: journalList
        )

        // Default extraction bean projection (`DefaultBeanPreferenceStore` + `DefaultBeanResolver`)
        if let defaultPref = defaultBeanPreferenceStore {
            let loadedConfig = try? await defaultPref.current()
            let skipping = (try? await defaultPref.isSkippingNextShot()) ?? false
            defaultBeanConfig = loadedConfig
            defaultBeanSkipNextShot = skipping
            defaultBeanRevision = await defaultPref.revision

            let snapshots: [DefaultBeanResolver.BatchSnapshot]
            if let inventory = beanInventoryStore {
                snapshots = await DefaultBeanResolver.snapshots(from: inventory, metadata: beanMetadataStore)
            } else {
                snapshots = []
            }
            let lookupSnapshot = beanDoseLookup
            let explicitPending = (beanPreparationState?.shotId == nil) ? beanPreparationState : nil
            effectiveBeanState = DefaultBeanResolver.resolve(
                defaultConfig: loadedConfig,
                skipNextShot: skipping,
                explicitPendingDose: explicitPending,
                batches: snapshots,
                lastDoseMgForBean: { beanId in
                    if let configured = metaBeans[beanId]?.defaultDoseMg, configured > 0 {
                        return configured
                    }
                    let resolved = lookupSnapshot.resolveDose(beanId: beanId, beanMeta: metaBeans[beanId])
                    return resolved.source == .brewStyleFallback ? nil : resolved.doseMg
                },
                beanDisplayNameFor: { beanId, fallback in
                    let name = metaBeans[beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (name?.isEmpty == false) ? name : fallback
                }
            )
            resolvedDefaultBadgeBatchId = DefaultBeanResolver.resolvedDefaultBadgeBatchId(
                defaultConfig: loadedConfig,
                batches: snapshots,
                lastDoseMgForBean: { beanId in
                    if let configured = metaBeans[beanId]?.defaultDoseMg, configured > 0 {
                        return configured
                    }
                    let resolved = lookupSnapshot.resolveDose(beanId: beanId, beanMeta: metaBeans[beanId])
                    return resolved.source == .brewStyleFallback ? nil : resolved.doseMg
                }
            )
        } else {
            defaultBeanConfig = nil
            defaultBeanSkipNextShot = false
            defaultBeanRevision = 0
            effectiveBeanState = (beanPreparationState?.shotId == nil)
                ? beanPreparationState.map { .explicitOverride(dose: $0) } ?? .none
                : .none
            resolvedDefaultBadgeBatchId = nil
        }

        await refreshShotReviewAttempts()
        syncIslandState()
    }

    func cupEstimate(for batch: BatchBalance) -> BeanCupEstimate.Estimate? {
        BeanCupEstimate.estimateForBatch(
            batch,
            beanMeta: beanMetadataSnapshot.beans[batch.batch.bean.id],
            lookup: beanDoseLookup
        )
    }

    func formatBeanLedgerReason(_ event: InventoryEvent) -> BeanLedgerReasonFormatter.Formatted {
        let labels: BeanLedgerReasonFormatter.Labels = (language == .chinese)
            ? .defaultChinese
            : .defaultEnglish
        return BeanLedgerReasonFormatter.format(
            event: event,
            lookupShot: { [beanShotOriginLookup] shotId in
                beanShotOriginLookup[shotId]
            },
            resolveCurveName: { [weak self] curveId in
                self?.resolveCurveDisplayName(for: curveId)
            },
            labels: labels
        )
    }

    func resolveCurveDisplayName(for curveId: String) -> String? {
        if let spec = AdvancedCurveCatalog.template(for: curveId) {
            return spec.name(localeIsZh: language == .chinese)
        }
        if let item = allCurveLibraryItems.first(where: { $0.id == curveId }) {
            return item.name
        }
        if let factory = factoryCurveCatalog?.curve(id: curveId) {
            return factory.name
        }
        if let custom = customCurves.first(where: { $0.id == curveId }) {
            return custom.name
        }
        if let seq = (userSequences + presetSequences).first(where: { $0.id == curveId }) {
            return seq.name
        }
        return nil
    }

    func isDefaultBeanBatchBadgeVisible(for batch: BatchBalance) -> Bool {
        let batchMeta = beanMetadataSnapshot.batches[batch.batch.id]
        let status = BeanMetadataStore.effectiveStorageStatus(batchMeta)
        let isDisabled = batchMeta?.archived == true
            || status.caseInsensitiveCompare(BeanMetadataStore.statusDone) == .orderedSame
            || status.caseInsensitiveCompare(BeanMetadataStore.statusFrozen) == .orderedSame
        return DefaultBeanResolver.shouldShowListDefaultBadge(
            batchId: batch.batch.id,
            beanId: batch.batch.bean.id,
            isDisabled: isDisabled,
            defaultBeanId: defaultBeanConfig?.beanId,
            resolvedTargetBatchId: resolvedDefaultBadgeBatchId
        )
    }

    func setDefaultBean(
        beanId: String,
        preferredBatchId: String? = nil,
        doseMg: Int64? = nil
    ) async throws {
        guard let pref = defaultBeanPreferenceStore else { return }
        try await pref.set(beanId: beanId, preferredBatchId: preferredBatchId, doseMg: doseMg)
        await refreshBeanAndJournalSnapshots()
    }

    @discardableResult
    func updateDefaultBeanDose(beanId: String, doseMg: Int64) async throws -> Bool {
        guard let pref = defaultBeanPreferenceStore else { return false }
        let updated = try await pref.updateDoseIfMatches(beanId: beanId, doseMg: doseMg)
        await refreshBeanAndJournalSnapshots()
        return updated
    }

    @discardableResult
    func updateDefaultBeanPreferredBatch(beanId: String, batchId: String?) async throws -> Bool {
        guard let pref = defaultBeanPreferenceStore else { return false }
        let updated = try await pref.updatePreferredBatchIfMatches(beanId: beanId, batchId: batchId)
        await refreshBeanAndJournalSnapshots()
        return updated
    }

    func clearDefaultBean() async throws {
        guard let pref = defaultBeanPreferenceStore else { return }
        try await pref.clear()
        await refreshBeanAndJournalSnapshots()
    }

    @discardableResult
    func skipDefaultBeanForNextShot() async throws -> Bool {
        guard let pref = defaultBeanPreferenceStore else { return false }
        let skipped = try await pref.skipNextShot()
        await refreshBeanAndJournalSnapshots()
        return skipped
    }

    @discardableResult
    func restoreDefaultBeanAfterSkip() async -> Bool {
        guard let pref = defaultBeanPreferenceStore else { return false }
        let restored = await pref.restoreAfterSkip()
        await refreshBeanAndJournalSnapshots()
        return restored
    }

    // MARK: - CoffeeHub v1 Readonly Lab / Roast Snapshot Lookups & BeanHub Deep Link

    var canOpenBeanHubApp: Bool {
        #if canImport(UIKit)
        guard let probe = URL(string: "beanhub://") else { return false }
        return UIApplication.shared.canOpenURL(probe)
        #else
        return false
        #endif
    }

    func beanHubDeepLinkURL(forBatchId batchId: String) -> URL? {
        let trimmed = batchId.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        guard !trimmed.isEmpty,
              let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        return URL(string: "beanhub://bean/\(encoded)")
    }

    func hasCoffeeHubLotMetadata(forBatchId batchId: String) -> Bool {
        coffeeHubLabRoastSnapshot.lotsByBatchId[batchId] != nil
    }

    func latestCoffeeHubMeasurement(
        forBatchId batchId: String,
        beanId: String
    ) -> CoffeeHubBeanLabMeasurement? {
        let snapshot = coffeeHubLabRoastSnapshot
        var lotIds: Set<String> = [batchId]
        if !beanId.isEmpty {
            lotIds.insert(beanId)
            for (lotId, meta) in snapshot.lotsByBatchId where meta.openHoyiBeanId == beanId {
                lotIds.insert(lotId)
            }
        }
        let exact = snapshot.measurementsById.values
            .filter { $0.beanLotId == batchId && $0.deletedAtMs == nil }
            .sorted { lhs, rhs in
                if lhs.measuredAtMs != rhs.measuredAtMs { return lhs.measuredAtMs > rhs.measuredAtMs }
                if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
                return lhs.id < rhs.id
            }
        if let hit = exact.first { return hit }
        return snapshot.measurementsById.values
            .filter { lotIds.contains($0.beanLotId) && $0.deletedAtMs == nil }
            .sorted { lhs, rhs in
                if lhs.measuredAtMs != rhs.measuredAtMs { return lhs.measuredAtMs > rhs.measuredAtMs }
                if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
                return lhs.id < rhs.id
            }
            .first
    }

    func latestCoffeeHubRoast(
        forBatchId batchId: String,
        beanId: String
    ) -> CoffeeHubRoastRecord? {
        let snapshot = coffeeHubLabRoastSnapshot
        var lotIds: Set<String> = [batchId]
        if !beanId.isEmpty {
            lotIds.insert(beanId)
            for (lotId, meta) in snapshot.lotsByBatchId where meta.openHoyiBeanId == beanId {
                lotIds.insert(lotId)
            }
        }
        let exact = snapshot.roastsById.values
            .filter { $0.beanLotId == batchId && $0.deletedAtMs == nil }
            .sorted { lhs, rhs in
                if lhs.roastedAtMs != rhs.roastedAtMs { return lhs.roastedAtMs > rhs.roastedAtMs }
                if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
                return lhs.id < rhs.id
            }
        if let hit = exact.first { return hit }
        return snapshot.roastsById.values
            .filter { lotIds.contains($0.beanLotId) && $0.deletedAtMs == nil }
            .sorted { lhs, rhs in
                if lhs.roastedAtMs != rhs.roastedAtMs { return lhs.roastedAtMs > rhs.roastedAtMs }
                if lhs.updatedAtMs != rhs.updatedAtMs { return lhs.updatedAtMs > rhs.updatedAtMs }
                return lhs.id < rhs.id
            }
            .first
    }

    func refreshShotReviewAttempts() async {
        guard let reviewStore = shotReviewAttemptsStore else {
            shotReviewAttempts = [:]
            aiCoordinator?.syncCompletionReviewResult(from: [:])
            return
        }
        await reviewStore.publishRetained(Set(historyEntries.map(\.id)))
        shotReviewAttempts = (try? await reviewStore.allEntries()) ?? [:]
        aiCoordinator?.syncCompletionReviewResult(from: shotReviewAttempts)
    }

    func shotReviewResult(for shotId: String) -> ShotReviewResult? {
        shotReviewAttempts[shotId]
    }

    // MARK: - Standalone Persistent AI Analysis Reports (`files/ai_analysis_reports_v1.json`)

    func refreshAiAnalysisReports() async {
        guard let reportStore = aiAnalysisReportStore else {
            aiAnalysisReports = []
            return
        }
        aiAnalysisReports = await reportStore.allReports()
    }

    func aiAnalysisReports(forShotId shotId: String) -> [AiAnalysisReport] {
        aiAnalysisReports.filter { $0.shotId == shotId }
    }

    @discardableResult
    func saveAiAnalysisReport(_ report: AiAnalysisReport) async -> AiAnalysisReport? {
        guard let reportStore = aiAnalysisReportStore else { return nil }
        let saved = try? await reportStore.upsert(report)
        await refreshAiAnalysisReports()
        notifyCloudDriveLocalChange(reason: "ai_report_saved")
        return saved
    }

    @discardableResult
    func deleteAiAnalysisReport(id: String) async -> Bool {
        guard let reportStore = aiAnalysisReportStore else { return false }
        let deviceId = cloudDriveSyncCoordinator.settings.deviceId
        let deleted = (try? await reportStore.delete(id: id, deletedByDeviceId: deviceId)) ?? false
        await refreshAiAnalysisReports()
        if deleted {
            notifyCloudDriveLocalChange(reason: "ai_report_deleted")
        }
        return deleted
    }

    @discardableResult
    func toggleAiAnalysisReportPinned(id: String) async -> AiAnalysisReport? {
        guard let reportStore = aiAnalysisReportStore,
              let current = aiAnalysisReports.first(where: { $0.id == id }) else {
            return nil
        }
        let updated = try? await reportStore.setPinned(id: id, isPinned: !current.isPinned)
        await refreshAiAnalysisReports()
        if updated != nil {
            notifyCloudDriveLocalChange(reason: "ai_report_pinned")
        }
        return updated
    }

    @discardableResult
    func addBeanBatch(
        eventId: String = UUID().uuidString.lowercased(),
        batch: BeanBatch
    ) async throws -> InventoryEvent {
        guard let inventory = beanInventoryStore else {
            throw BeanInventoryError.persistenceFailed("BeanInventoryStore unavailable")
        }
        let event = try await inventory.addBatch(eventId: eventId, batch: batch)
        await refreshBeanAndJournalSnapshots()
        return event
    }

    @discardableResult
    func adjustBeanBatch(
        eventId: String = UUID().uuidString.lowercased(),
        batchId: String,
        deltaMg: Int64,
        reason: String
    ) async throws -> InventoryEvent {
        guard let inventory = beanInventoryStore else {
            throw BeanInventoryError.persistenceFailed("BeanInventoryStore unavailable")
        }
        let event = try await inventory.adjust(eventId: eventId, batchId: batchId, deltaMg: deltaMg, reason: reason)
        await refreshBeanAndJournalSnapshots()
        return event
    }

    func updateBeanMetadata(beanId: String, _ edit: @Sendable (BeanMetadata) -> BeanMetadata) async throws {
        guard let meta = beanMetadataStore else {
            throw BeanMetadataError.persistenceFailed("BeanMetadataStore unavailable")
        }
        try await meta.editBeanProfile(beanId: beanId, edit)
        await refreshBeanAndJournalSnapshots()
    }

    func updateBatchMetadata(batchId: String, _ edit: @Sendable (BatchMetadata) -> BatchMetadata) async throws {
        guard let meta = beanMetadataStore else {
            throw BeanMetadataError.persistenceFailed("BeanMetadataStore unavailable")
        }
        try await meta.editBatchProfile(batchId: batchId, edit)
        await refreshBeanAndJournalSnapshots()
    }

    // MARK: - Manual Bean Lifecycle Transactions & 6s Lossless Undo

    @discardableResult
    func markBeanBatchDone(
        batchId: String,
        displayName: String,
        zeroRemaining: Bool = true,
        reason: String? = nil
    ) async throws -> BeanLifecycleOps.LifecycleUndo {
        guard let inventory = beanInventoryStore, let meta = beanMetadataStore else {
            throw BeanLifecycleError.invalidState("豆仓存储暂不可用")
        }
        let effectiveReason = reason ?? (language == .chinese ? "标记喝完归零" : "Marked finished")
        let undo = try await BeanLifecycleOps.markDoneBatches(
            batchIds: [batchId],
            zeroRemaining: zeroRemaining,
            zeroReason: effectiveReason,
            inventory: inventory,
            metadata: meta,
            preparation: beanPreparationStore,
            defaultBean: defaultBeanPreferenceStore
        )
        await refreshBeanAndJournalSnapshots()
        notifyCloudDriveLocalChange(reason: "bean_mark_done")
        armPendingBeanLifecycleUndo(
            labelZh: "已标记「\(displayName)」喝完",
            labelEn: "Marked \(displayName) as finished",
            token: undo
        )
        return undo
    }

    @discardableResult
    func restoreBeanBatch(batchId: String) async throws -> BeanLifecycleOps.LifecycleUndo {
        guard let inventory = beanInventoryStore, let meta = beanMetadataStore else {
            throw BeanLifecycleError.invalidState("豆仓存储暂不可用")
        }
        let undo = try await BeanLifecycleOps.restoreBatches(
            batchIds: [batchId],
            inventory: inventory,
            metadata: meta
        )
        await refreshBeanAndJournalSnapshots()
        notifyCloudDriveLocalChange(reason: "bean_restore")
        return undo
    }

    @discardableResult
    func softDeleteBeanBatch(
        batchId: String,
        displayName: String
    ) async throws -> BeanLifecycleOps.LifecycleUndo {
        guard let inventory = beanInventoryStore, let meta = beanMetadataStore else {
            throw BeanLifecycleError.invalidState("豆仓存储暂不可用")
        }
        let undo = try await BeanLifecycleOps.softDeleteBatches(
            batchIds: [batchId],
            inventory: inventory,
            metadata: meta,
            preparation: beanPreparationStore,
            defaultBean: defaultBeanPreferenceStore
        )
        await refreshBeanAndJournalSnapshots()
        notifyCloudDriveLocalChange(reason: "bean_soft_delete")
        armPendingBeanLifecycleUndo(
            labelZh: "已删除「\(displayName)」批次",
            labelEn: "Deleted batch \(displayName)",
            token: undo
        )
        return undo
    }

    @discardableResult
    func undoPendingBeanLifecycle() async throws -> Bool {
        guard let pending = pendingBeanLifecycleUndo,
              let inventory = beanInventoryStore,
              let meta = beanMetadataStore else {
            return false
        }
        dismissPendingBeanLifecycleUndo()
        let restored = await BeanLifecycleOps.undoLifecycle(
            pending.token,
            undoReason: language == .chinese ? "撤销豆仓操作" : "Undo bean lifecycle action",
            inventory: inventory,
            metadata: meta,
            preparation: beanPreparationStore,
            defaultBean: defaultBeanPreferenceStore
        )
        await refreshBeanAndJournalSnapshots()
        if restored {
            notifyCloudDriveLocalChange(reason: "bean_lifecycle_undo")
        }
        return restored
    }

    func dismissPendingBeanLifecycleUndo() {
        pendingBeanUndoExpiryTask?.cancel()
        pendingBeanUndoExpiryTask = nil
        pendingBeanLifecycleUndo = nil
    }

    private func armPendingBeanLifecycleUndo(
        labelZh: String,
        labelEn: String,
        token: BeanLifecycleOps.LifecycleUndo
    ) {
        pendingBeanUndoExpiryTask?.cancel()
        let item = PendingBeanLifecycleUndo(
            actionLabelZh: labelZh,
            actionLabelEn: labelEn,
            token: token
        )
        pendingBeanLifecycleUndo = item
        let itemId = item.id
        pendingBeanUndoExpiryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            if self.pendingBeanLifecycleUndo?.id == itemId {
                self.pendingBeanLifecycleUndo = nil
                self.pendingBeanUndoExpiryTask = nil
            }
        }
    }

    func toggleTodayMenuHidden(batchId: String) async throws {
        guard let menu = todayBeanMenuStore else { return }
        let isHidden = try await menu.isBatchHidden(batchId)
        _ = try await menu.setBatchHidden(batchId, hidden: !isHidden)
        todayMenuSnapshot = try await menu.snapshot()
    }

    func toggleTodayMenuHold(batchId: String) async throws {
        guard let menu = todayBeanMenuStore else { return }
        let isShown = try await menu.isHoldBatchShown(batchId)
        _ = try await menu.setHoldBatchShown(batchId, shown: !isShown)
        todayMenuSnapshot = try await menu.snapshot()
    }

    func setTodayMenuSignature(_ signature: String) async throws {
        guard let menu = todayBeanMenuStore else { return }
        _ = try await menu.setBarSignature(signature)
        todayMenuSnapshot = try await menu.snapshot()
    }

    @discardableResult
    func prepareBeanDose(
        batchId: String,
        doseMg: Int64,
        eventId: String = UUID().uuidString.lowercased()
    ) async throws -> BeanPreparationDose {
        guard let prep = beanPreparationStore, let inventory = beanInventoryStore else {
            throw BeanPreparationError.persistenceFailed("BeanPreparationStore unavailable")
        }
        guard let balance = await inventory.batch(id: batchId) else {
            throw BeanPreparationError.invalidArgument("Batch not found: \(batchId)")
        }
        let dose = try await prep.prepare(
            eventId: eventId,
            batchId: batchId,
            beanId: balance.batch.bean.id,
            beanName: balance.batch.bean.name,
            amountMg: doseMg,
            inventory: inventory
        )
        await refreshBeanAndJournalSnapshots()
        return dose
    }

    func clearPreparedBeanDose() async throws {
        guard let prep = beanPreparationStore else { return }
        try await prep.cancel()
        await refreshBeanAndJournalSnapshots()
    }

    @discardableResult
    func claimBeanDoseIfReady(shotId: String, passive: Bool = false) async throws -> BeanPreparationDose? {
        guard let prep = beanPreparationStore else { return nil }
        let metaBeans = beanMetadataSnapshot.beans
        let lookup = beanDoseLookup
        let lastDoseProvider: @Sendable (String) -> Int64? = { beanId in
            if let configured = metaBeans[beanId]?.defaultDoseMg, configured > 0 {
                return configured
            }
            let resolved = lookup.resolveDose(beanId: beanId, beanMeta: metaBeans[beanId])
            return resolved.source == .brewStyleFallback ? nil : resolved.doseMg
        }
        let claimed: BeanPreparationDose?
        if passive {
            claimed = await DefaultBeanShotBinder.claimForPassiveShot(
                shotId: shotId,
                preparation: prep,
                inventory: beanInventoryStore,
                metadata: beanMetadataStore,
                preference: defaultBeanPreferenceStore,
                lastDoseMgForBean: lastDoseProvider,
                nowMs: wallNowMsInternal()
            )
        } else {
            claimed = await DefaultBeanShotBinder.claimForAppShot(
                shotId: shotId,
                preparation: prep,
                inventory: beanInventoryStore,
                metadata: beanMetadataStore,
                preference: defaultBeanPreferenceStore,
                lastDoseMgForBean: lastDoseProvider
            )
        }
        beanPreparationState = await prep.current()
        unconfirmedDoseBanner = await prep.unconfirmedDoseForIsland(active: isShotActiveOrUnsettled || manualShotActive)
        syncIslandState()
        return claimed
    }

    func cleanupAbandonedShotBeanClaim(shotId: String) async {
        guard let prep = beanPreparationStore else { return }
        _ = try? await prep.releaseClaim(shotId: shotId)
        _ = await DefaultBeanShotBinder.cleanupReleasedDefaultDose(preparation: prep)
        await refreshBeanAndJournalSnapshots()
    }

    @discardableResult
    func settleBeanPreparationIfNeeded(
        shotId: String? = nil,
        evidence: BeanPreparationShotEvidence? = nil
    ) async throws -> BeanSettlementReport {
        guard let prep = beanPreparationStore,
              let journal = brewJournalStore,
              let inventory = beanInventoryStore else {
            return BeanSettlementReport(outcome: .none)
        }
        let report = try await prep.settlePending(
            journal: journal,
            inventory: inventory,
            evidenceProvider: { requestedId in
                guard let shotId, requestedId == shotId else { return nil }
                return evidence
            }
        )
        lastBeanSettlementReport = report
        await refreshBeanAndJournalSnapshots()
        return report
    }

    @discardableResult
    func revertSettledBeanShot(
        shotId: String,
        reason: String = "撤销误关联萃取"
    ) async throws -> BeanRevertOutcome {
        guard let prep = beanPreparationStore,
              let inventory = beanInventoryStore,
              let journal = brewJournalStore else {
            return .notEligible
        }
        let outcome = try await DefaultBeanShotBinder.revertSettledShot(
            shotId: shotId,
            preparation: prep,
            inventory: inventory,
            journal: journal,
            preference: defaultBeanPreferenceStore,
            reason: reason
        )
        await refreshBeanAndJournalSnapshots()
        if outcome == .reverted {
            await notifyLanShotReverted(shotId: shotId, reason: reason)
        }
        return outcome
    }

    func updateBrewJournalNotes(
        shotId: String,
        _ transform: (inout BrewJournalNotes) -> Void
    ) async throws {
        guard let journal = brewJournalStore else {
            throw BrewJournalError.persistenceFailed("BrewJournalStore unavailable")
        }
        let existing = await journal.find(id: shotId)
        var notes = existing?.notes ?? BrewJournalNotes()
        transform(&notes)
        try await journal.editUserNotes(id: shotId, notes: notes)
        await refreshBeanAndJournalSnapshots()
        scheduleLanShotUpdatedEvent(shotId: shotId)
    }

    func loadShotSamples(shotId: String) async -> [ShotPoint] {
        await loadHistorySamples(id: shotId)
    }

    // MARK: - Post-Shot Lifecycle Wiring (Usage Ledger, Journal, Bean Settlement, Feedback)

    func claimAndBeginFeedbackOnShotStart(shotId: String, curveItem: CurveLibraryItem?, slot: Int) async {
        let radarKind = resolveAcousticRadarShotKind(curveItem: curveItem)
        let radarTargetWeight = resolveAcousticRadarTargetWeightHundredthsGram(
            kind: radarKind,
            curveItem: curveItem
        )
        beginAcousticRadarForShot(
            shotId: shotId,
            kind: radarKind,
            targetWeightHundredthsGram: radarTargetWeight,
            startedAtMs: activeShotStartMonotonicMs ?? monotonicNowMsInternal()
        )
        _ = try? await claimBeanDoseIfReady(shotId: shotId, passive: false)
        let preinfusion = curveItem?.factoryCurve?.preinfusionSeconds
            ?? curveItem?.customDocument?.configuration?.preinfusionSeconds
            ?? 0
        brewFeedbackTracker.begin(shotId: shotId, slot: slot, preinfusionSeconds: preinfusion)
        activeFeedbackShotId = shotId
    }

    private func isLowPressureProfile(curveId: String, sequenceDocument: CurveSequenceDocument?) async -> Bool {
        if sequenceDocument != nil || CurveSequenceDocument.isSequenceId(curveId) {
            return true
        }
        if let spec = AdvancedCurveCatalog.template(for: curveId) {
            let stages = spec.profile.stages
            guard !stages.isEmpty else { return false }
            return stages.allSatisfy { stage in
                stage.action.isFlow || stage.action.isBloom || stage.targetTenths <= 20
            }
        }
        if let custom = await customCurveStore?.find(id: curveId) {
            if let adv = custom.advancedProfile {
                guard !adv.stages.isEmpty else { return false }
                return adv.stages.allSatisfy { stage in
                    stage.action.isFlow || stage.action.isBloom || stage.targetTenths <= 20
                }
            }
            if custom.controlMode == .flow || custom.controlMode == .flowRaw {
                return true
            }
            guard !custom.stages.isEmpty else { return false }
            return custom.stages.enumerated().allSatisfy { index, stage in
                custom.isFlowStage(index: index) || stage.target <= 20
            }
        }
        if let factory = factoryCurveCatalog?.curve(id: curveId) {
            let count = min(max(factory.segmentCount, 1), 4)
            let targets = factory.targets.prefix(count)
            guard !targets.isEmpty else { return false }
            return targets.enumerated().allSatisfy { index, target in
                let isFlow = factory.variableFlowLogic && index > 0
                return isFlow || target <= 20
            }
        }
        return false
    }

    func recordPostShotM2SideEffects(
        shotId: String,
        curveId: String,
        slot: Int,
        isPassiveShot: Bool = false,
        status: ShotStatus,
        reason: String?,
        startedAtMs: Int64,
        endedAtMs: Int64,
        elapsedMs: Int64,
        observedRunning: Bool,
        points: [ShotPoint],
        finalWeightHundredths: Int?,
        sequenceDocument: CurveSequenceDocument?
    ) async {
        let validSlot: Int? = (1...9).contains(slot) ? slot : nil
        let elapsedSeconds: Int? = elapsedMs > 0 ? min(max(Int(elapsedMs / 1_000), 0), 65_535) : nil

        // 1. Curve usage ledger (+ recipe fingerprint when applicable).
        if curveId != ShotHistoryStore.manualCurveId && curveId != ShotHistoryStore.leverAutoCurveId,
           let ledger = curveUsageLedger {
            _ = try? await ledger.record(shotId: shotId, curveId: curveId, startedAtMs: startedAtMs)
            if let sequenceDocument, let fp = try? CurveSequenceDocument.fingerprint(sequenceDocument) {
                _ = try? await ledger.attachFingerprint(shotId: shotId, fingerprint: fp)
            } else if AdvancedCurveProfile.isPresetId(curveId),
                      let spec = AdvancedCurveCatalog.template(for: curveId),
                      let presetDoc = try? AdvancedCurveCatalog.toDocument(spec, localeIsZh: true),
                      let fp = try? CustomCurveFingerprint.of(presetDoc) {
                _ = try? await ledger.attachFingerprint(shotId: shotId, fingerprint: fp)
            } else if curveId.hasPrefix("draft-"),
                      let custom = await customCurveStore?.find(id: curveId),
                      let fp = try? CustomCurveFingerprint.of(custom) {
                _ = try? await ledger.attachFingerprint(shotId: shotId, fingerprint: fp)
            }
        }

        // 2. Brew journal observation (conditional schema v6 with `slot`).
        if let journal = brewJournalStore {
            let obs = BrewJournalObservation(
                id: shotId,
                curveId: curveId,
                startedAtMs: startedAtMs,
                endedAtMs: endedAtMs,
                elapsedMs: elapsedMs > 0 ? elapsedMs : nil,
                status: status,
                reason: reason,
                weightHundredthsGram: status == .ended ? finalWeightHundredths : nil,
                observedMachineElapsedSeconds: elapsedSeconds,
                timingEvidenceVersion: elapsedSeconds != nil ? 1 : 0,
                observedSampleCoverageMs: elapsedMs > 0 ? elapsedMs : nil,
                machineTimingInterrupted: status == .unknown ? true : false,
                slot: validSlot
            )
            try? await journal.observe(obs)
        }

        // 3. Delayed bean settlement + DefaultBeanShotBinder post-shot cleanup, dose memory & skip reset.
        let wasPassiveClaimed = await beanPreparationStore?.isPassiveClaimed(shotId: shotId) ?? false
        let lowPressure = await isLowPressureProfile(curveId: curveId, sequenceDocument: sequenceDocument)
        let confirmedBeverageFinal = points
            .last(where: { $0.beverageSource == .confirmed && $0.beverageHundredthsGram != nil })?
            .beverageHundredthsGram
        let classifierCompletionWeight: RealExtractionClassifier.CompletionWeight? = {
            if let confirmedBeverageFinal {
                return RealExtractionClassifier.CompletionWeight(hundredthsGram: confirmedBeverageFinal, source: .beverage)
            }
            return finalWeightHundredths.map {
                RealExtractionClassifier.CompletionWeight(hundredthsGram: $0, source: .rawScale)
            }
        }()
        let evidence = BeanPreparationShotEvidence(
            status: status,
            curveId: curveId,
            slot: validSlot,
            observedRunning: observedRunning,
            observedMachineElapsedSeconds: elapsedSeconds,
            observedSampleCoverageMs: elapsedMs > 0 ? elapsedMs : nil,
            machineTimingInterrupted: status == .unknown,
            stopReason: reason,
            endedAtMs: endedAtMs,
            isLowPressureProfile: lowPressure,
            points: points,
            completionWeight: classifierCompletionWeight
        )
        let settlement = try? await settleBeanPreparationIfNeeded(shotId: shotId, evidence: evidence)
        await DefaultBeanShotBinder.onShotFinished(
            completedCup: status == .ended,
            evidence: evidence,
            passiveConfirmed: wasPassiveClaimed || isPassiveShot,
            settlement: settlement,
            preparation: beanPreparationStore,
            inventory: beanInventoryStore,
            metadata: beanMetadataStore,
            preference: defaultBeanPreferenceStore
        )
        await refreshBeanAndJournalSnapshots()
        if status == .ended {
            await notifyLanShotCompleted(
                shotId: shotId,
                curveId: curveId,
                elapsedMs: elapsedMs,
                finalWeightHundredths: finalWeightHundredths
            )
        }

        // 4. Local audio encouragement trigger (delegates playback via `onBrewFeedbackReady`).
        if let fbId = activeFeedbackShotId, fbId == shotId {
            let observedEnd = (status == .ended)
            let completionWeight: CompletionWeight? = {
                if let confirmedBeverageFinal {
                    return CompletionWeight(hundredthsGram: confirmedBeverageFinal, source: .beverage)
                }
                return finalWeightHundredths.map {
                    CompletionWeight(hundredthsGram: $0, source: .rawScale)
                }
            }()
            let feedback = brewFeedbackTracker.finish(
                shotId: fbId,
                observedEnd: observedEnd,
                completionWeight: completionWeight,
                allowShortBeanSettled: settlement?.settled == true
            )
            activeFeedbackShotId = nil
            if brewFeedbackEnabled,
               let feedback,
               BrewFeedbackCompletion.allowed(
                   observedEnd: observedEnd,
                   coffeeState: coffeeState,
                   alarmBits: latestAlarmBits.map(Int.init),
                   stopReason: reason.flatMap(StopReason.init(rawValue:))
               ) {
                onBrewFeedbackReady?(feedback.level)
            }
        }

        // 5. v0.11.0 Brew Acoustic Radar finish cue (yields `.shotComplete` when voice encouragement is on).
        finishAcousticRadarForShot(status: status, reason: reason, isPassiveShot: isPassiveShot)

        await refreshCurveLibrarySnapshots()
    }

    // MARK: - Media, Share Preferences & Backup API (Task 11)

    func updatePageBackground(_ config: PageBackgroundConfig) async {
        let previous = pageBackgroundConfig
        pageBackgroundConfig = config
        do {
            try await preferencesStore.writeEntries(
                [AppBackupSpec.backgroundPointerKey: .string(config.key)],
                group: .pageBackground
            )
        } catch {
            pageBackgroundConfig = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    func setBrewFeedbackEnabled(_ enabled: Bool) async {
        let previous = brewFeedbackEnabled
        brewFeedbackEnabled = enabled
        do {
            try await preferencesStore.writeEntries(
                [Self.idleTimerKey: .bool(enabled)],
                group: .brewFeedback
            )
        } catch {
            brewFeedbackEnabled = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    func updateShotShareOptions(_ options: ShotShareOptions) async {
        let previous = shotShareOptions
        shotShareOptions = options
        do {
            try await preferencesStore.writeEntries(
                Self.encodeShotShareOptions(options),
                group: .shotShareWorkbench
            )
        } catch {
            shotShareOptions = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    @discardableResult
    func updateShotPrintShopSignature(_ signature: String) async -> Bool {
        let cleaned = TodayBeanMenuStore.cleanOptionalSignature(
            String(signature.prefix(ShotShareRenderInput.maxShopSignatureLength))
        )
        do {
            var entries = try await preferencesStore.readEntries(group: .shotPrintPreferences)
            entries[TodayBeanMenuStore.keySharedShopSignature] = .string(cleaned ?? "")
            try await preferencesStore.writeEntries(entries, group: .shotPrintPreferences)
            if let menu = todayBeanMenuStore, let snap = try? await menu.snapshot() {
                todayMenuSnapshot = snap
            }
            return true
        } catch {
            statusBannerMessage = error.localizedDescription
            return false
        }
    }

    func updateCurveShareOptions(_ options: CurveShareOptions) async {
        let previous = curveShareOptions
        curveShareOptions = options
        do {
            try await preferencesStore.writeEntries(
                Self.encodeCurveShareOptions(options),
                group: .curveShareWorkbench
            )
        } catch {
            curveShareOptions = previous
            statusBannerMessage = error.localizedDescription
        }
    }

    func exportBackup(kind: AppBackupKind = .manual, to destinationURL: URL) async throws -> AppBackupManifest {
        guard let engine = appBackupEngine else {
            throw AppBackupError.ioError("AppBackupEngine unavailable")
        }
        isBackupOperationInFlight = true
        defer { isBackupOperationInFlight = false }
        let manifest = try await withLanExportWriteBarrier {
            try await engine.exportBackup(
                kind: kind,
                appInfo: makeTraceAppInfoInternal(),
                to: destinationURL
            )
        }
        lastBackupManifest = manifest
        return manifest
    }

    func inspectBackup(at archiveURL: URL) async throws -> AppBackupManifest {
        guard let engine = appBackupEngine else {
            throw AppBackupError.ioError("AppBackupEngine unavailable")
        }
        return try await engine.inspectBackup(at: archiveURL)
    }

    func restoreBackup(from archiveURL: URL) async throws -> AppBackupManifest {
        guard let engine = appBackupEngine else {
            throw AppBackupError.ioError("AppBackupEngine unavailable")
        }
        let liveLanWriteBusy = await lanCoordinator?.checkHasInFlightWriteTransaction() ?? false
        guard !isDeviceBusyForBackup, !liveLanWriteBusy else {
            throw AppBackupError.deviceOperationActive
        }
        isBackupOperationInFlight = true
        defer { isBackupOperationInFlight = false }
        // Cancel all in-flight AI turns, compaction, OCR, and automatic shot reviews, suspend/drain
        // LAN servers (emitting `: server-reloading-backup`), and invalidate all DomainEditorDraftTokens
        // BEFORE swapping files on disk.
        await prepareShotCameraForBackupRestore()
        await prepareAiForBackupRestore()
        await prepareLanForBackupRestore()
        do {
            let manifest = try await engine.restoreBackup(
                from: archiveURL,
                isDeviceOperationActive: isDeviceBusyForBackup
            )
            lastBackupManifest = manifest
            await reloadAllM2StoresAfterRestore()
            return manifest
        } catch {
            await reloadAiAfterBackupRestore()
            await reloadLanAfterBackupRestore()
            await reloadShotCameraAfterBackupRestore()
            throw error
        }
    }

    /// Re-opens all M2/M5a/M5b/M5c stores and reloads preferences & snapshots after a backup restore.
    func reloadAllM2StoresAfterRestore() async {
        stopPendingDeletionCountdown()
        pendingCurveDeletionState.clear()
        pendingDeletionBanner = nil
        dismissPendingBeanLifecycleUndo()
        setShotHistoryStoreInternal(try? ShotHistoryStore(sandbox: sandbox))
        await instantiateM2Stores(sandbox: sandbox)
        try? await beanSyncLinkStore?.reloadFromDisk()
        await defaultBeanPreferenceStore?.reloadAfterExternalChange()
        await shotReviewAttemptsStore?.reloadFromDisk()
        await aiAnalysisReportStore?.reloadFromDisk()
        await reloadPreferencesFromExtension()
        await reloadM2PreferencesAndSnapshots()
        await refreshHistory()
        await reloadAiAfterBackupRestore()
        await reloadLanAfterBackupRestore()
        await reloadShotCameraAfterBackupRestore()
        await refreshDiagnosticsStorage()
    }

    // MARK: - Share Workbench Preference Codecs

    private static func encodeShotShareOptions(_ options: ShotShareOptions) -> [String: PreferenceValue] {
        [
            "theme": .string(options.theme.rawValue),
            "show_bean_flavor": .bool(options.showBeanFlavor),
            "show_notes": .bool(options.showNotes),
            "show_signature": .bool(options.showSignature),
            "include_recipe_qr": .bool(options.includeRecipeQr),
            "include_ai_report": .bool(options.includeAiReport),
            "show_pressure": .bool(options.showPressure),
            "show_water_flow": .bool(options.showWaterFlow),
            "show_scale_flow": .bool(options.showScaleFlow),
            "show_temperature": .bool(options.showTemperature),
        ]
    }

    private static func decodeShotShareOptions(_ entries: [String: PreferenceValue]) -> ShotShareOptions {
        var result = ShotShareOptions()
        if case .string(let rawTheme) = entries["theme"] { result.theme = ShareCardTheme.fromKey(rawTheme) }
        if case .bool(let v) = entries["show_bean_flavor"] { result.showBeanFlavor = v }
        if case .bool(let v) = entries["show_notes"] { result.showNotes = v }
        if case .bool(let v) = entries["show_signature"] { result.showSignature = v }
        if case .bool(let v) = entries["include_recipe_qr"] { result.includeRecipeQr = v }
        if case .bool(let v) = entries["include_ai_report"] { result.includeAiReport = v }
        if case .bool(let v) = entries["show_pressure"] { result.showPressure = v }
        if case .bool(let v) = entries["show_water_flow"] { result.showWaterFlow = v }
        if case .bool(let v) = entries["show_scale_flow"] { result.showScaleFlow = v }
        if case .bool(let v) = entries["show_temperature"] { result.showTemperature = v }
        return result
    }

    private static func encodeCurveShareOptions(_ options: CurveShareOptions) -> [String: PreferenceValue] {
        [
            "theme": .string(options.theme.rawValue),
            "include_qr": .bool(options.includeQr),
            "brew_note": .string(options.brewNote),
        ]
    }

    private static func decodeCurveShareOptions(_ entries: [String: PreferenceValue]) -> CurveShareOptions {
        var result = CurveShareOptions()
        if case .string(let rawTheme) = entries["theme"] { result.theme = ShareCardTheme.fromKey(rawTheme) }
        if case .bool(let v) = entries["include_qr"] { result.includeQr = v }
        if case .string(let v) = entries["brew_note"] { result.brewNote = v }
        return result
    }
}
