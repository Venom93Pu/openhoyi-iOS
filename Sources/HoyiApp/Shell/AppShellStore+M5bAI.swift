import Foundation
import HoyiAI
import HoyiData
import HoyiDiagnostics
import HoyiPresentation
import HoyiProtocol
import HoyiSession

// MARK: - AppShellStore M5b HOYI.AI Lifecycle, Routing & Read-Only Bridge

extension AppShellStore {
    // MARK: - UI Convenience Projections

    var isAiMockMode: Bool {
        aiCoordinator?.isMockMode ?? (runtimeMode == .mock)
    }

    var aiActiveProfile: AiProviderProfile? {
        aiCoordinator?.activeProfile
    }

    var aiReasoningEffort: AiReasoningEffort {
        aiCoordinator?.reasoningEffort ?? .defaultEffort
    }

    var aiExtractionReviewDotState: AiExtractionReviewDotState {
        aiCoordinator?.extractionReviewDotState ?? .hidden
    }

    var aiCompletionReviewTicket: CompletionShotReviewTicket? {
        aiCoordinator?.completionReviewTicket
    }

    var aiCompletionReviewResult: ShotReviewResult? {
        aiCoordinator?.completionReviewResult
    }

    // MARK: - Single-Point Sheet Routing & Deep-Analysis Entry Points

    func openAiWorkbench(
        contextShotId: String? = nil,
        completionShotId: String? = nil,
        initialSection: AiWorkbenchSheetRequest.InitialSection = .chat,
        initialPrompt: String? = nil
    ) {
        let validContext = contextShotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil }
        let validCompletion = completionShotId.flatMap { ExtractionSamplesProjection.isValidShotId($0) ? $0 : nil }
        aiCoordinator?.setContextShotScope(validContext ?? validCompletion)
        activeAiWorkbenchRequest = AiWorkbenchSheetRequest(
            contextShotId: validContext,
            completionShotId: validCompletion,
            initialSection: initialSection,
            initialPrompt: initialPrompt
        )
    }

    /// Opens HOYI.AI scoped strictly to one exact historical `shotId` ("AI 深入分析本杯").
    func openAiDeepAnalysis(forShotId shotId: String) {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        let prompt = language == .chinese
            ? "请结合这杯萃取的采样曲线、参数与点评，帮我深入分析表现并给出下一杯调整建议。"
            : "Analyze this shot's recorded samples, recipe parameters, and review in depth, and suggest next-cup adjustments."
        openAiWorkbench(
            contextShotId: shotId,
            completionShotId: nil,
            initialSection: .chat,
            initialPrompt: prompt
        )
    }

    /// Atomically consumes the one-shot `CompletionShotReview` ticket for `shotId` and opens
    /// HOYI.AI scoped strictly to that exact completed shot.
    func openAiFromCompletionReview(shotId: String) async {
        guard ExtractionSamplesProjection.isValidShotId(shotId) else { return }
        _ = await aiCoordinator?.consumeCompletionReviewTicket(shotId: shotId)
        openAiDeepAnalysis(forShotId: shotId)
    }

    func openAiProviderManager() {
        openAiWorkbench(initialSection: .providerManager)
    }

    func openAiUsageSheet() {
        openAiWorkbench(initialSection: .usage)
    }

    func closeAiWorkbench() {
        aiCoordinator?.dismissEditorHandoff()
        activeAiWorkbenchRequest = nil
    }

    /// Display-only curve recommendation handoff (`present_curve_cards`, strictly `writes: false`).
    /// Selects the curve and navigates to Extraction / Home WITHOUT auto-starting extraction.
    func openRecommendedCurveInExtraction(curveId: String) async {
        guard !isNavigationLocked else {
            statusBannerMessage = strings("extraction_nav_locked_toast")
            return
        }
        await selectCurve(id: curveId)
        closeAiWorkbench()
        selectDestination(.brew)
    }

    // MARK: - Native Editor Handoff Manual-Save Commits (Zero Direct AI Writes)

    @discardableResult
    func commitAiCurveDraft(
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
            await aiCoordinator?.markProposalCommitted(id: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if isStaleProposalError(err) {
                aiCoordinator?.markProposalStale(id: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitAiSequenceDraft(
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
            await aiCoordinator?.markProposalCommitted(id: proposalId)
            return saved
        } catch let err as DomainProposalValidationError {
            if isStaleProposalError(err) {
                aiCoordinator?.markProposalStale(id: proposalId)
            }
            throw err
        }
    }

    @discardableResult
    func commitAiBeanDraft(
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
            await aiCoordinator?.markProposalCommitted(id: proposalId)
        } else {
            aiCoordinator?.markProposalStale(id: proposalId)
        }
        return committed
    }

    @discardableResult
    func commitAiBrewReviewDraft(
        proposalId: String,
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
            await aiCoordinator?.markProposalCommitted(id: proposalId)
        } else {
            aiCoordinator?.markProposalStale(id: proposalId)
        }
        return saved
    }

    // MARK: - Automatic Shot Review & Post-Shot Trigger

    @discardableResult
    func triggerShotReviewIfEligible(forShotId shotId: String) async -> AutomaticShotReviewOutcome {
        guard let coordinator = aiCoordinator else { return .skipped }
        return await coordinator.triggerShotReviewIfEligible(
            shotId: shotId,
            retainedShotIds: Set(historyEntries.map(\.id))
        )
    }

    func handlePersistedShotForAiReview(
        entry: ShotHistoryEntry,
        points: [ShotPoint],
        observedRunning: Bool
    ) {
        guard let coordinator = aiCoordinator else { return }
        coordinator.handleShotPersisted(
            entry: entry,
            points: points,
            observedRunning: observedRunning,
            retainedShotIds: Set(historyEntries.map(\.id))
        )
    }

    // MARK: - Sandbox Lifecycle & Backup-Restore Concurrency Barriers

    func bootstrapAiForCurrentSandbox() async {
        let targetMode = runtimeMode
        let targetSandbox = sandbox
        let dataSource = AppReadOnlyAiDataSource(store: self, expectedSandbox: targetSandbox)
        let mockStores = makeCurrentMockAiStoresIfApplicable(for: targetSandbox)

        let coordinator = AppAiCoordinator(
            sandbox: targetSandbox,
            preferencesStore: preferencesStore,
            liveCredentialVault: targetMode == .live ? credentialVault : nil,
            shotReviewAttemptsStore: shotReviewAttemptsStore,
            aiAnalysisReportStore: aiAnalysisReportStore,
            mockStores: mockStores,
            traceStore: traceStore,
            dataSource: dataSource,
            resolveReportMetadata: { [weak self] shotId in
                guard let self, let shotId else { return (nil, nil, nil) }
                let entry = self.historyEntries.first(where: { $0.id == shotId })
                let journal = self.brewJournalEntries[shotId]
                let curveId = entry?.curveId ?? journal?.observation.curveId
                let curveName = curveId.flatMap { self.resolveCurveDisplayName(for: $0) }
                let beanName = journal?.notes.beanName
                return (curveId: curveId, curveName: curveName, beanName: beanName)
            },
            onShotReviewLedgerDidChange: { [weak self] in
                guard let self else { return }
                await self.refreshShotReviewAttempts()
                self.aiCoordinator?.syncCompletionReviewResult(from: self.shotReviewAttempts)
            },
            onAiAnalysisReportDidChange: { [weak self] in
                guard let self else { return }
                await self.refreshAiAnalysisReports()
                self.notifyCloudDriveLocalChange(reason: "ai_report_saved")
            },
            onAiSessionDidChange: { [weak self] in
                guard let self else { return }
                self.notifyCloudDriveLocalChange(reason: "ai_session_updated")
            },
            loadShotRecordForReview: { [weak self] shotId in
                guard let self,
                      let entry = self.historyEntries.first(where: { $0.id == shotId }) else {
                    return nil
                }
                let points = await self.loadHistorySamples(id: shotId)
                return (entry: entry, points: points)
            },
            localeIsZh: { [weak self] in
                (self?.language ?? .chinese) == .chinese
            }
        )

        setAiCoordinatorInternal(coordinator)
        await coordinator.bootstrap()
        guard runtimeMode == targetMode, sandbox == targetSandbox else {
            await coordinator.teardownForSandboxSwitch()
            return
        }
        coordinator.syncCompletionReviewResult(from: shotReviewAttempts)
    }

    func teardownAiForSandboxSwitch() async {
        pendingCurveAiHandoffRequest = nil
        activeAiWorkbenchRequest = nil
        if let existing = aiCoordinator {
            setAiCoordinatorInternal(nil)
            await existing.teardownForSandboxSwitch()
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
    }

    /// Invoked BEFORE `AppBackupEngine.restoreBackup` touches disk.
    func prepareAiForBackupRestore() async {
        pendingCurveAiHandoffRequest = nil
        activeAiWorkbenchRequest = nil
        if let coordinator = aiCoordinator {
            await coordinator.prepareForBackupRestore()
        } else {
            await DomainEditorDraftTokens.shared.invalidateAll()
        }
    }

    /// Invoked AFTER `AppBackupEngine.restoreBackup` and `reloadAllM2StoresAfterRestore()` complete
    /// (and also in the error/rollback path so the coordinator never remains latched in restore mode).
    func reloadAiAfterBackupRestore() async {
        let retainedIds = Set(historyEntries.map(\.id))
        let mockStores = makeCurrentMockAiStoresIfApplicable(for: sandbox)
        if let coordinator = aiCoordinator {
            await coordinator.reloadAfterBackupRestore(
                retainedShotIds: retainedIds,
                shotReviewAttemptsStore: shotReviewAttemptsStore,
                aiAnalysisReportStore: aiAnalysisReportStore,
                mockStores: mockStores
            )
            coordinator.syncCompletionReviewResult(from: shotReviewAttempts)
        }
    }

    private func makeCurrentMockAiStoresIfApplicable(for targetSandbox: StorageSandbox) -> AiMockSandboxStores? {
        guard targetSandbox.mode == .mock else { return nil }
        return try? AiMockSandboxStores(
            sandbox: targetSandbox,
            curveStore: customCurveStore,
            beanInventory: beanInventoryStore,
            beanMetadata: beanMetadataStore,
            sequenceStore: curveSequenceStore,
            brewJournal: brewJournalStore,
            shotReviewAttempts: shotReviewAttemptsStore,
            factoryCatalog: factoryCurveCatalog,
            draftTokens: .shared
        )
    }

    private func isStaleProposalError(_ error: DomainProposalValidationError) -> Bool {
        switch error {
        case .draftExpired, .staleRevision, .baselineMismatch:
            return true
        case .payloadTooLarge, .duplicateKey, .invalidArguments, .targetInUse, .unavailable:
            return false
        }
    }
}

// MARK: - Strictly Read-Only `AiReadOnlyDataSource` Adapter (Zero BLE / Zero Direct Writes)

@MainActor
private final class WeakAppShellStoreBox {
    weak var store: AppShellStore?

    init(_ store: AppShellStore) {
        self.store = store
    }
}

/// Read-only snapshot and anti-ABA draft-token staging adapter bridging `AppShellStore` to `HoyiAI`.
///
/// Security boundary:
/// - Never exposes `LiveRuntimeBridge`, `CentralManagerCoordinator`, `GattQueue`, `ExtractionController`,
///   or any writable Store handle into `HoyiAI`.
/// - `stage*DraftToken` ONLY registers a one-shot token in `DomainEditorDraftTokens.shared` for a
///   native SwiftUI editor; disk persistence occurs exclusively when the user taps Save.
private struct AppReadOnlyAiDataSource: AiReadOnlyDataSource {
    private let box: WeakAppShellStoreBox
    private let expectedSandbox: StorageSandbox

    @MainActor
    init(store: AppShellStore, expectedSandbox: StorageSandbox) {
        self.box = WeakAppShellStoreBox(store)
        self.expectedSandbox = expectedSandbox
    }

    func currentStatusSnapshot() async -> (
        machine: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot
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

            let freshAlarmBits: UInt16?
            if TelemetryFreshness.isFresh(atMs: store.effectiveAlarmAtMsInternal, nowMs: nowMs) {
                freshAlarmBits = store.latestAlarmBits
            } else {
                freshAlarmBits = nil
            }

            let machineSnap = DomainReadOnlyQuery.MachineStatusSnapshot(
                connectionStatus: Self.connectionStatusString(for: store.coffeeState),
                connectionState: store.coffeeState.rawValue,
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
                connectionStatus: Self.connectionStatusString(for: store.scaleState),
                connectionState: store.scaleState.rawValue,
                telemetryAgeMs: scaleAgeMs,
                telemetryFresh: scaleFresh,
                weightGrams: scaleObs.map { Double($0.hundredthsGram) / 100.0 },
                flowGramsPerSecond: scaleObs?.hundredthsGramPerSecond.map { Double($0) / 100.0 },
                batteryPercent: store.latestScaleBatteryPercent
            )

            return (machineSnap, scaleSnap)
        }
    }

    func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return DomainReadOnlyQuery.MachineContextSnapshot(
                    serviceBound: false,
                    connectionStatus: "disconnected",
                    connectionState: DeviceState.disconnected.rawValue
                )
            }
            let nowMs = store.currentMonotonicNowMsInternal
            let settingsAgeMs = store.effectiveSettingsAtMsInternal.map { max(0, nowMs - $0) }
            let freshAlarmBits: UInt16? = TelemetryFreshness.isFresh(atMs: store.effectiveAlarmAtMsInternal, nowMs: nowMs)
                ? store.latestAlarmBits
                : nil

            let slots: [DomainReadOnlyQuery.PresetSlotSummary] = PresetSlots.userFacingSlots.map { slot in
                let label = (try? PresetSlots.label(slot: slot)) ?? "\(slot)"
                let curveId = store.quickSlotCurveIds[slot]
                let name = curveId.flatMap { store.resolveCurveDisplayName(for: $0) }
                let kind: String
                if let curveId {
                    if CurveSequenceDocument.isSequenceId(curveId) {
                        kind = "sequence"
                    } else if curveId.hasPrefix("draft-") {
                        kind = "local"
                    } else {
                        kind = "factory"
                    }
                } else {
                    kind = "empty"
                }
                return DomainReadOnlyQuery.PresetSlotSummary(
                    slot: slot,
                    label: label,
                    curveId: curveId,
                    name: name,
                    kind: kind
                )
            }

            return DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: store.isBootstrapped,
                connectionStatus: Self.connectionStatusString(for: store.coffeeState),
                connectionState: store.coffeeState.rawValue,
                settings: store.latestSettings,
                settingsAgeMs: settingsAgeMs,
                weeklySleep: store.latestSleepSchedule,
                sleepUnconfigured: store.latestSettings?.sleepScheduleEnabled == false && store.latestSleepSchedule == nil,
                alarmBits: freshAlarmBits,
                presetSlots: slots
            )
        }
    }

    func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
        let (customStore, fallbackCustom, factoryCurves) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, [CustomCurveDocument](), [FactoryCurve]())
            }
            return (store.customCurveStore, store.customCurves, store.factoryCurveCatalog?.curves ?? [])
        }
        let liveCustom: [CustomCurveDocument]
        if let customStore {
            liveCustom = await customStore.list()
        } else {
            liveCustom = fallbackCustom
        }
        return liveCustom.map(DomainReadOnlyQuery.fromDocument)
            + factoryCurves.map(DomainReadOnlyQuery.fromFactory)
    }

    func customCurveDocument(id: String) async -> CustomCurveDocument? {
        let customStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CustomCurveStore? }
            return store.customCurveStore
        }
        return await customStore?.find(id: id)
    }

    func factoryCurve(id: String) async -> FactoryCurve? {
        await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil }
            return store.factoryCurveCatalog?.curve(id: id)
        }
    }

    func beansSnapshot() async -> AiBeansReadOnlySnapshot {
        let handles = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (
                    nil as BeanInventoryStore?,
                    nil as BeanMetadataStore?,
                    nil as BeanPreparationStore?,
                    [String: String]()
                )
            }
            var names: [String: String] = [:]
            for item in store.allCurveLibraryItems {
                names[item.id] = item.name
            }
            for factory in store.factoryCurveCatalog?.curves ?? [] where names[factory.id] == nil {
                names[factory.id] = factory.name
            }
            for custom in store.customCurves where names[custom.id] == nil {
                names[custom.id] = custom.name
            }
            for seq in store.userSequences + store.presetSequences where names[seq.id] == nil {
                names[seq.id] = seq.name
            }
            return (store.beanInventoryStore, store.beanMetadataStore, store.beanPreparationStore, names)
        }

        let batches = await handles.0?.batches() ?? []
        let beanMeta = await handles.1?.all() ?? [:]
        let batchMeta = await handles.1?.allBatches() ?? [:]
        let prep = await handles.2?.current()

        return AiBeansReadOnlySnapshot(
            batches: batches,
            beanMetadata: beanMeta,
            batchMetadata: batchMeta,
            preparation: prep,
            todayEpochDay: BeanCalendarDay.todayEpochDay(),
            metadataAvailable: handles.1 != nil,
            preparationAvailable: handles.2 != nil,
            curveNames: handles.3
        )
    }

    func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        let userDocs = await seqStore?.list() ?? []
        return AiCurveSequencesReadOnlySnapshot(
            sequences: CurveSequenceCatalog.allPresets + userDocs,
            localSequencesAvailable: seqStore != nil
        )
    }

    func curveSequenceDocument(id: String) async -> CurveSequenceDocument? {
        if let preset = CurveSequenceCatalog.find(id: id) {
            return preset
        }
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        return await seqStore?.find(id: id)
    }

    func extractionHistoryEntries() async -> [BrewJournalEntry] {
        let (journal, history) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BrewJournalStore?, nil as ShotHistoryStore?)
            }
            return (store.brewJournalStore, store.shotHistoryStore)
        }
        let journalEntries = await journal?.entries() ?? []
        let historyEntries = await history?.entries() ?? []
        return BrewJournalStore.mergedWithShotHistory(
            journalEntries: journalEntries,
            historyEntries: historyEntries
        )
    }

    func curveDisplayNames() async -> [String: String] {
        let (customStore, snapshotNames) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, [String: String]())
            }
            var names: [String: String] = [:]
            for item in store.allCurveLibraryItems {
                names[item.id] = item.name
            }
            for factory in store.factoryCurveCatalog?.curves ?? [] where names[factory.id] == nil {
                names[factory.id] = factory.name
            }
            for custom in store.customCurves where names[custom.id] == nil {
                names[custom.id] = custom.name
            }
            for seq in store.userSequences + store.presetSequences where names[seq.id] == nil {
                names[seq.id] = seq.name
            }
            return (store.customCurveStore, names)
        }
        var names = snapshotNames
        if let customStore {
            for doc in await customStore.list() {
                names[doc.id] = doc.name
            }
        }
        return names
    }

    func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
        let history = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as ShotHistoryStore? }
            return store.shotHistoryStore
        }
        guard let history else { return [] }
        return try await history.loadSamples(id: shotId)
    }

    // MARK: - Zero-Write Draft Proposal Validation & One-Shot Token Staging

    func validateCurveProposal(
        argumentsJSON: String,
        availableImageIds: Set<String>
    ) async throws -> DomainCustomCurveProposal {
        let (customStore, catalog) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, nil as BundledFactoryCurveCatalog?)
            }
            return (store.customCurveStore, store.factoryCurveCatalog)
        }
        guard let customStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        return try await DomainCurveProposalValidator.validate(
            argumentsJSON: argumentsJSON,
            store: customStore,
            resolveFactory: { id in catalog?.curve(id: id) },
            availableImageIds: availableImageIds
        )
    }

    func stageCurveDraftToken(
        proposal: DomainCustomCurveProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let (customStore, catalog) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as CustomCurveStore?, nil as BundledFactoryCurveCatalog?)
            }
            return (store.customCurveStore, store.factoryCurveCatalog)
        }
        guard let customStore else {
            throw DomainProposalValidationError.unavailable("CustomCurveStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putCurve(
            proposal: proposal,
            store: customStore,
            resolveFactory: { id in catalog?.curve(id: id) },
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted
        )
    }

    func stageBeanDraftToken(
        proposal: DomainBeanProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let (inventory, metadata) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BeanInventoryStore?, nil as BeanMetadataStore?)
            }
            return (store.beanInventoryStore, store.beanMetadataStore)
        }
        guard let inventory, let metadata else {
            throw DomainProposalValidationError.unavailable("Bean stores unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putBean(
            proposal: proposal,
            beanExists: { beanId in
                await inventory.batches().contains { $0.batch.bean.id == beanId }
            },
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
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
            },
            onCommitted: onCommitted
        )
    }

    func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        guard let seqStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        return try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: argumentsJSON,
            store: seqStore
        )
    }

    func stageSequenceDraftToken(
        proposal: DomainSequenceProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let seqStore = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as CurveSequenceStore? }
            return store.curveSequenceStore
        }
        guard let seqStore else {
            throw DomainProposalValidationError.unavailable("CurveSequenceStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putSequence(
            proposal: proposal,
            store: seqStore,
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted
        )
    }

    func validateBrewReviewProposal(
        argumentsJSON: String,
        selectedHistoryId: String?
    ) async throws -> DomainBrewReviewProposal {
        let (journal, inventory) = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else {
                return (nil as BrewJournalStore?, nil as BeanInventoryStore?)
            }
            return (store.brewJournalStore, store.beanInventoryStore)
        }
        guard let journal else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        return try await DomainActionProposalValidator.validateReview(
            argumentsJSON: argumentsJSON,
            journal: journal,
            findBean: { beanId in
                await inventory?.batches().first(where: { $0.batch.bean.id == beanId })?.batch.bean
            },
            selectedHistoryId: selectedHistoryId
        )
    }

    func stageBrewReviewDraftToken(
        proposal: DomainBrewReviewProposal,
        originCurrent: @escaping @Sendable () async -> Bool,
        onCommitted: @escaping @Sendable () async -> Void
    ) async throws -> String? {
        let journal = await MainActor.run {
            guard let store = box.store, store.sandbox == expectedSandbox else { return nil as BrewJournalStore? }
            return store.brewJournalStore
        }
        guard let journal else {
            throw DomainProposalValidationError.unavailable("BrewJournalStore unavailable")
        }
        let boxRef = box
        let sandboxRef = expectedSandbox
        return try await DomainEditorDraftTokens.shared.putReview(
            proposal: proposal,
            journal: journal,
            originCurrent: {
                let sandboxStillCurrent = await MainActor.run { boxRef.store?.sandbox == sandboxRef }
                guard sandboxStillCurrent else { return false }
                return await originCurrent()
            },
            onCommitted: onCommitted
        )
    }

    private static func connectionStatusString(for state: DeviceState) -> String {
        switch state {
        case .ready:
            return "connected"
        case .connecting, .discovering, .subscribing, .initializing, .synchronizing:
            return "connecting"
        case .unsupported:
            return "unsupported"
        case .failed:
            return "failed"
        case .disconnected:
            return "disconnected"
        }
    }
}
