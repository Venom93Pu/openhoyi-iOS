import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("HOYI.AI Full-Module Ops, Read-Before-Mutate & v2 Action Cards")
struct AiFullModuleOpsTests {
    private actor FullOpsFixture: AiReadOnlyDataSource {
        let curveStore: CustomCurveStore
        let sequenceStore: CurveSequenceStore
        let inventory: BeanInventoryStore
        let metadata: BeanMetadataStore
        let preparation: BeanPreparationStore
        let defaultBean: DefaultBeanPreferenceStore
        let journal: BrewJournalStore
        let shotStore: ShotHistoryStore
        let factoryCatalog: BundledFactoryCurveCatalog
        let library: CurveLibrary
        let draftTokens: DomainEditorDraftTokens

        var presetSlots: [Int: String] = [1: "factory-v3-001"]
        var activeCurveIds: Set<String> = []
        var activeShotIds: Set<String> = []

        init(sandbox: StorageSandbox, draftTokens: DomainEditorDraftTokens) throws {
            self.curveStore = try CustomCurveStore(sandbox: sandbox)
            self.sequenceStore = try CurveSequenceStore(sandbox: sandbox)
            self.inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
            self.metadata = try BeanMetadataStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
            self.preparation = try BeanPreparationStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
            self.defaultBean = DefaultBeanPreferenceStore(sandbox: sandbox)
            self.journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
            self.shotStore = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_760_000_000_000 })
            self.factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
            self.library = CurveLibrary(
                factoryCatalog: factoryCatalog,
                customCurveStore: curveStore,
                sequenceStore: sequenceStore
            )
            self.draftTokens = draftTokens
        }

        func setPresetSlot(_ slot: Int, curveId: String?) {
            presetSlots[slot] = curveId
        }

        func currentStatusSnapshot() async -> (
            machine: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(
                    connectionStatus: "connected",
                    connectionState: "CONNECTED",
                    telemetryAgeMs: 100,
                    telemetryFresh: true,
                    observedMode: "idle",
                    brewing: false,
                    sleepState: "awake",
                    asleep: false,
                    brewTemperatureC: 93.0,
                    brewPressureBar: 0.0
                ),
                DomainReadOnlyQuery.ScaleStatusSnapshot(
                    connectionStatus: "connected",
                    connectionState: "CONNECTED",
                    telemetryAgeMs: 100,
                    telemetryFresh: true,
                    weightGrams: 0.0,
                    flowGramsPerSecond: 0.0,
                    batteryPercent: 95
                )
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "connected",
                connectionState: "CONNECTED",
                settings: nil,
                settingsAgeMs: nil,
                weeklySleep: nil,
                sleepUnconfigured: true,
                alarmBits: 0
            )
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
            let customDocs = await curveStore.list()
            return customDocs.map(DomainReadOnlyQuery.fromDocument)
                + factoryCatalog.curves.prefix(4).map(DomainReadOnlyQuery.fromFactory)
        }

        func customCurveDocument(id: String) async -> CustomCurveDocument? {
            await curveStore.find(id: id)
        }

        func factoryCurve(id: String) async -> FactoryCurve? {
            factoryCatalog.curve(id: id)
        }

        func beansSnapshot() async -> AiBeansReadOnlySnapshot {
            let batches = await inventory.batches()
            let beanMeta = await metadata.all()
            let batchMeta = await metadata.allBatches()
            let prep = await preparation.current()
            let defBean = try? await defaultBean.current()
            let events = await inventory.events()
            let items = await library.items()
            let curveNames = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.name) })
            return AiBeansReadOnlySnapshot(
                batches: batches,
                beanMetadata: beanMeta,
                batchMetadata: batchMeta,
                preparation: prep,
                todayEpochDay: 20_500,
                metadataAvailable: true,
                preparationAvailable: true,
                curveNames: curveNames,
                defaultBean: defBean,
                events: events
            )
        }

        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot {
            AiCurveSequencesReadOnlySnapshot(
                sequences: await sequenceStore.list() + CurveSequenceCatalog.allPresets,
                localSequencesAvailable: true
            )
        }

        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? {
            if let user = await sequenceStore.find(id: id) { return user }
            return CurveSequenceCatalog.find(id: id)
        }

        func extractionHistoryEntries() async -> [BrewJournalEntry] {
            await journal.entries()
        }

        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            try await shotStore.loadSamples(id: shotId)
        }

        func isShotActive(_ shotId: String) async -> Bool {
            activeShotIds.contains(shotId)
        }

        func isCurveInUse(_ curveId: String) async -> Bool {
            activeCurveIds.contains(curveId)
        }

        func affectedPresetSlots(forCurveId curveId: String) async -> [Int] {
            presetSlots.filter { $0.value == curveId }.keys.sorted()
        }

        func currentPresetSlotCurveId(slot: Int) async -> String? {
            presetSlots[slot]
        }

        func validateCurveProposal(
            argumentsJSON: String,
            availableImageIds: Set<String>
        ) async throws -> DomainCustomCurveProposal {
            let catalog = factoryCatalog
            return try await DomainCurveProposalValidator.validate(
                argumentsJSON: argumentsJSON,
                store: curveStore,
                resolveFactory: { catalog.curve(id: $0) },
                availableImageIds: availableImageIds
            )
        }

        func validateBeanProposal(argumentsJSON: String) async throws -> DomainBeanProposal {
            try await DomainActionProposalValidator.validateBean(
                argumentsJSON: argumentsJSON,
                inventory: inventory,
                metadata: metadata,
                library: library
            )
        }

        func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
            try await DomainActionProposalValidator.validateSequence(
                argumentsJSON: argumentsJSON,
                store: sequenceStore
            )
        }

        func validateBrewReviewProposal(
            argumentsJSON: String,
            selectedHistoryId: String?
        ) async throws -> DomainBrewReviewProposal {
            let inv = inventory
            return try await DomainActionProposalValidator.validateReview(
                argumentsJSON: argumentsJSON,
                journal: journal,
                findBean: { beanId in
                    await inv.batches().first(where: { $0.batch.bean.id == beanId })?.batch.bean
                },
                selectedHistoryId: selectedHistoryId
            )
        }
    }

    private func makeSandbox(prefix: String) throws -> (URL, StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return (base, StorageSandbox(mode: .live, baseDirectory: base))
    }

    private func sampleCurve(name: String = "Test Custom Curve") -> CustomCurveDocument {
        CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450),
            ],
            totalWaterLimitMl: 80,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 3,
                firstDurationSeconds: 5,
                compensationHundredthsGram: 100,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            ),
            category: "中烘"
        )
    }

    // MARK: - 1. Read-Before-Mutate Anti-Hallucination & All 7 New Proposal Tools + Card Round-Trip

    @Test("readBeforeMutateEnforcesSameTurnReadsAndAllSevenNewProposalToolsStageValidRoundTrippableCards")
    func readBeforeMutateEnforcesSameTurnReadsAndAllSevenNewProposalToolsStageValidRoundTrippableCards() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-full-ops")
        defer { try? FileManager.default.removeItem(at: base) }

        let tokens = DomainEditorDraftTokens()
        let coords = AiProposalSessionCoordinators(draftTokens: tokens)
        let fx = try FullOpsFixture(sandbox: sandbox, draftTokens: tokens)
        let registry = AiToolRegistry(dataSource: fx, proposals: coords)

        // Seed 1 bean batch, 1 shot with consumption event, 1 custom curve.
        let batch = BeanBatch(id: "batch-op-1", bean: Bean(id: "bean-op-1", name: "Colombia Pink Bourbon"), initialMg: 250_000)
        _ = try await fx.inventory.addBatch(eventId: "seed-op", batch: batch, occurredAtEpochMs: 1_760_000_000_000)
        _ = try await fx.inventory.consume(
            eventId: BeanPreparationStore.consumeEventId(shotId: "shot-op-1"),
            batchId: "batch-op-1",
            amountMg: 18_000,
            occurredAtEpochMs: 1_760_000_050_000
        )
        try await fx.journal.observe(BrewJournalObservation(
            id: "shot-op-1",
            curveId: "factory-v3-001",
            startedAtMs: 1_760_000_050_000,
            endedAtMs: 1_760_000_080_000,
            elapsedMs: 30_000,
            status: .ended,
            weightHundredthsGram: 3600
        ))
        let curve = sampleCurve(name: "Pink Bourbon 9bar")
        try await fx.curveStore.save(curve)

        let ctx = AiToolExecutionContext(profile: AiProviderPresetCatalog.defaultDeepSeekProfile())
        await registry.beginTurn()

        // A. Before reading anything, mutating an un-read batchId MUST be rejected with sanitized error!
        let blindStock = await registry.execute(
            call: AiToolCall(
                id: "blind-1",
                name: "propose_bean_stock_adjust",
                argumentsJSON: #"{"items":[{"batchId":"batch-op-1","mode":"set_remaining","targetGrams":200,"reason":"盘点"}]}"#
            ),
            context: ctx
        )
        let blindObj = try #require(AiWireJSON.parseJSONObjectString(blindStock.contentJSON))
        #expect(blindObj["status"] as? String == "invalid_arguments")
        #expect(blindObj["saved"] as? Bool == false)
        #expect((blindObj["error"] as? String)?.isEmpty == false)

        // B. Read bean_ledger, bean_inventory, extraction_history, and curves -> populates same-turn allowlists!
        let ledgerRes = await registry.execute(
            call: AiToolCall(id: "r-ledger", name: "bean_ledger", argumentsJSON: #"{"shotId":"shot-op-1"}"#),
            context: ctx
        )
        let ledgerObj = try #require(AiWireJSON.parseJSONObjectString(ledgerRes.contentJSON))
        #expect((ledgerObj["total"] as? Int) == 1)
        _ = await registry.execute(call: AiToolCall(id: "r-beans", name: "bean_inventory", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "r-hist", name: "extraction_history", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "r-curves", name: "curves", argumentsJSON: "{}"), context: ctx)

        // C. Stage 6 coexisting new proposal tools in one turn (zero disk mutations!).
        let pStock = await registry.execute(
            call: AiToolCall(
                id: "p1",
                name: "propose_bean_stock_adjust",
                argumentsJSON: #"{"items":[{"batchId":"batch-op-1","mode":"set_remaining","targetGrams":210.5,"reason":"电子秤盘点"}]}"#
            ),
            context: ctx
        )
        #expect(pStock.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pLifecycle = await registry.execute(
            call: AiToolCall(
                id: "p2",
                name: "propose_bean_lifecycle",
                argumentsJSON: #"{"operation":"set_default_bean","beanId":"bean-op-1","batchId":"batch-op-1","doseGrams":18.5}"#
            ),
            context: ctx
        )
        #expect(pLifecycle.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pPrep = await registry.execute(
            call: AiToolCall(
                id: "p3",
                name: "propose_bean_preparation",
                argumentsJSON: #"{"operation":"prepare","batchId":"batch-op-1","doseGrams":18.0}"#
            ),
            context: ctx
        )
        #expect(pPrep.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pCleanup = await registry.execute(
            call: AiToolCall(
                id: "p4",
                name: "propose_shot_cleanup",
                argumentsJSON: #"{"shotIds":["shot-op-1"],"revertBeans":true}"#
            ),
            context: ctx
        )
        #expect(pCleanup.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pMeta = await registry.execute(
            call: AiToolCall(
                id: "p5",
                name: "propose_curve_meta",
                argumentsJSON: #"{"curveId":"\#(curve.id)","name":"Pink Bourbon Bloom","category":"浅烘"}"#
            ),
            context: ctx
        )
        #expect(pMeta.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pSlot = await registry.execute(
            call: AiToolCall(
                id: "p6",
                name: "propose_preset_slot",
                argumentsJSON: #"{"slot":2,"curveId":"\#(curve.id)"}"#
            ),
            context: ctx
        )
        #expect(pSlot.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let snap = await coords.snapshot()
        #expect(snap.pendingActions.count == 6)

        // Verify card codec round-trip & risk-tier flags for all 6 staged cards!
        for staged in snap.pendingActions {
            let encoded = try staged.card.encode()
            let decoded = try DomainActionCard.decode(encoded)
            #expect(decoded == staged.card)
            #expect(decoded.kind.supportsInlineUndo == true)
        }
        #expect(snap.pendingActions.first(where: { $0.card.kind == .shotCleanup })?.card.kind.isDangerConfirm == true)
        #expect(snap.pendingActions.first(where: { $0.card.kind == .beanStockAdjust })?.card.kind.isLightweightDirectApply == true)

        // D. Next turn resets allowlists -> calling propose_delete_curve_or_sequence without reading curves fails first, succeeds after reading!
        await coords.cancelAll()
        await registry.beginTurn()
        let delBlind = await registry.execute(
            call: AiToolCall(
                id: "p7-blind",
                name: "propose_delete_curve_or_sequence",
                argumentsJSON: #"{"id":"\#(curve.id)"}"#
            ),
            context: ctx
        )
        let delBlindObj = try #require(AiWireJSON.parseJSONObjectString(delBlind.contentJSON))
        #expect(delBlindObj["status"] as? String == "invalid_arguments")

        _ = await registry.execute(call: AiToolCall(id: "r-curves-2", name: "curves", argumentsJSON: "{}"), context: ctx)
        let delOk = await registry.execute(
            call: AiToolCall(
                id: "p7-ok",
                name: "propose_delete_curve_or_sequence",
                argumentsJSON: #"{"id":"\#(curve.id)"}"#
            ),
            context: ctx
        )
        #expect(delOk.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let delCard = try #require(await coords.snapshot().pendingActions.first?.card)
        #expect(delCard.kind == .curveDelete)
        #expect(delCard.kind.isDangerConfirm == true)
        #expect(delCard.kind.supportsInlineUndo == true)
    }

    // MARK: - 2. Explicit Null Clearing, lastGrind, grind <= 160 & extraction_history untilMs

    @Test("explicitNullClearLastGrindSingleLineGrindLimitAndExtractionHistoryUntilMsPreserveV072Pagination")
    func explicitNullClearLastGrindSingleLineGrindLimitAndExtractionHistoryUntilMsPreserveV072Pagination() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-null-until")
        defer { try? FileManager.default.removeItem(at: base) }

        let tokens = DomainEditorDraftTokens()
        let coords = AiProposalSessionCoordinators(draftTokens: tokens)
        let fx = try FullOpsFixture(sandbox: sandbox, draftTokens: tokens)
        let registry = AiToolRegistry(dataSource: fx, proposals: coords)

        let batch = BeanBatch(id: "batch-clr", bean: Bean(id: "bean-clr", name: "Washed Gesha"), initialMg: 200_000)
        _ = try await fx.inventory.addBatch(eventId: "seed-clr", batch: batch, occurredAtEpochMs: 1_760_000_000_000)
        try await fx.metadata.editBeanProfile(beanId: "bean-clr", updatedAtMs: 1_760_000_000_000) { cur in
            var next = cur
            next.roaster = "Old Roaster"
            next.lastGrind = "18.5 clicks"
            return next
        }
        try await fx.journal.observe(BrewJournalObservation(id: "shot-old", curveId: "factory-v3-001", startedAtMs: 1_760_000_100_000, status: .ended))
        try await fx.journal.observe(BrewJournalObservation(id: "shot-new", curveId: "factory-v3-001", startedAtMs: 1_760_000_500_000, status: .ended))
        try await fx.journal.editUserNotes(
            id: "shot-new",
            notes: BrewJournalNotes(grind: "18 clicks", taste: "花香", rating: 4),
            nowMs: 1_760_000_501_000
        )

        let ctx = AiToolExecutionContext(profile: AiProviderPresetCatalog.defaultDeepSeekProfile())
        await registry.beginTurn()

        // 1. extraction_history untilMs filters out shot-new while still keeping default limit 50 (v0.7.2 preserved).
        let histUntil = await registry.execute(
            call: AiToolCall(id: "h-until", name: "extraction_history", argumentsJSON: #"{"untilMs":1760000200000}"#),
            context: ctx
        )
        let histObj = try #require(AiWireJSON.parseJSONObjectString(histUntil.contentJSON))
        let items = try #require(histObj["items"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items[0]["shotId"] as? String == "shot-old")

        // Read all beans & full history for RBM.
        _ = await registry.execute(call: AiToolCall(id: "h-all", name: "extraction_history", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "b-all", name: "bean_inventory", argumentsJSON: "{}"), context: ctx)

        // 2. edit_bean_batch supports lastGrind and explicit null clearing (roaster: null -> "").
        let editRes = await registry.execute(
            call: AiToolCall(
                id: "b-edit-clr",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-clr","roaster":null,"lastGrind":"C40 16 clicks"}"#
            ),
            context: ctx
        )
        #expect(editRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let stagedBean = try #require(await coords.snapshot().pendingActions.first)
        if case .bean(let prop) = stagedBean.typedProposal {
            #expect(prop.roaster == nil)
            #expect(prop.editBaseline?.roaster == "Old Roaster")
            #expect(prop.lastGrind == "C40 16 clicks")
        } else {
            Issue.record("Expected bean edit proposal")
        }

        // 3. propose_brew_review rejects grind > 160 chars or multiline, and accepts explicit null clear for taste/rating!
        let longGrind = String(repeating: "a", count: 161)
        let badGrindRes = await registry.execute(
            call: AiToolCall(
                id: "r-bad-grind",
                name: "propose_brew_review",
                argumentsJSON: #"{"shotId":"shot-new","grind":"\#(longGrind)"}"#
            ),
            context: ctx
        )
        let badGrindObj = try #require(AiWireJSON.parseJSONObjectString(badGrindRes.contentJSON))
        #expect(badGrindObj["status"] as? String == "invalid_arguments")

        let clearRevRes = await registry.execute(
            call: AiToolCall(
                id: "r-clear",
                name: "propose_brew_review",
                argumentsJSON: #"{"shotId":"shot-new","taste":null,"rating":null,"grind":"EK43 2.3"}"#
            ),
            context: ctx
        )
        #expect(clearRevRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let stagedRev = try #require(await coords.snapshot().pendingActions.first(where: { $0.card.kind == .brewReview }))
        if case .brewReview(let rev) = stagedRev.typedProposal {
            #expect(rev.after.taste.isEmpty)
            #expect(rev.after.rating == nil)
            #expect(rev.after.grind == "EK43 2.3")
        } else {
            Issue.record("Expected brew review proposal")
        }
    }
}
