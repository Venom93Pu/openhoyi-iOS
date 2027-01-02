import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("v0.10.0 Wave 4A: HOYI.AI & DomainBridge PR #386 P0 Advanced Curves Sync")
struct AiAdvancedCurvesSyncTests {
    // MARK: - Test Fixture (Zero BLE, Real HoyiData Stores via DomainBridge)

    private actor AdvancedCurvesFixture: AiReadOnlyDataSource {
        let curveStore: CustomCurveStore
        let sequenceStore: CurveSequenceStore
        let inventory: BeanInventoryStore
        let metadata: BeanMetadataStore
        let journal: BrewJournalStore
        let shotStore: ShotHistoryStore
        let factoryCatalog: BundledFactoryCurveCatalog
        let library: CurveLibrary
        let draftTokens: DomainEditorDraftTokens

        private var slotBindings: [Int: String] = [
            1: AdvancedCurveCatalog.idBlooming,
            2: "factory-v3-001",
        ]
        private var customAdvancedPresetOverride: [String: CustomCurveDocument]?

        init(sandbox: StorageSandbox, draftTokens: DomainEditorDraftTokens) throws {
            self.curveStore = try CustomCurveStore(sandbox: sandbox)
            self.sequenceStore = try CurveSequenceStore(sandbox: sandbox)
            self.inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
            self.metadata = try BeanMetadataStore(sandbox: sandbox, clock: { 1_760_000_000_000 })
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

        func setAdvancedPresetOverrides(_ map: [String: CustomCurveDocument]?) {
            customAdvancedPresetOverride = map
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
                    telemetryAgeMs: 80,
                    telemetryFresh: true,
                    weightGrams: 0.0,
                    flowGramsPerSecond: 0.0,
                    batteryPercent: 95
                )
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            let names = await curveDisplayNames()
            let slots: [DomainReadOnlyQuery.PresetSlotSummary] = PresetSlots.userFacingSlots.map { slot in
                let label = (try? PresetSlots.label(slot: slot)) ?? "\(slot)"
                let cid = slotBindings[slot]
                return DomainReadOnlyQuery.PresetSlotSummary(
                    slot: slot,
                    label: label,
                    curveId: cid,
                    name: cid.flatMap { names[$0] },
                    kind: DomainReadOnlyQuery.presetSlotKind(for: cid)
                )
            }
            return DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "connected",
                connectionState: "CONNECTED",
                settings: nil,
                settingsAgeMs: nil,
                weeklySleep: nil,
                sleepUnconfigured: true,
                alarmBits: 0,
                presetSlots: slots
            )
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
            let customDocs = await curveStore.list()
            let presets = await advancedPresetCurves()
            let factorySubset = Array(factoryCatalog.curves.prefix(4))
            return DomainReadOnlyQuery.curveSummaries(
                custom: customDocs,
                advancedPresets: presets,
                factory: factorySubset
            )
        }

        func customCurveDocument(id: String) async -> CustomCurveDocument? {
            await curveStore.find(id: id)
        }

        func factoryCurve(id: String) async -> FactoryCurve? {
            factoryCatalog.curve(id: id)
        }

        func advancedPresetCurves() async -> [CustomCurveDocument] {
            if let override = customAdvancedPresetOverride {
                return Array(override.values).sorted { $0.id < $1.id }
            }
            return AdvancedCurveCatalog.builtInDocuments()
        }

        func advancedPresetCurve(id: String) async -> CustomCurveDocument? {
            if let override = customAdvancedPresetOverride {
                return override[id]
            }
            guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id),
                  let spec = AdvancedCurveCatalog.template(for: id) else {
                return nil
            }
            return try? AdvancedCurveCatalog.toDocument(spec)
        }

        func beansSnapshot() async -> AiBeansReadOnlySnapshot {
            let batches = await inventory.batches()
            let beanMeta = await metadata.all()
            let batchMeta = await metadata.allBatches()
            let items = await library.items()
            let names = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.name) })
            return AiBeansReadOnlySnapshot(
                batches: batches,
                beanMetadata: beanMeta,
                batchMetadata: batchMeta,
                preparation: nil,
                todayEpochDay: 20_500,
                metadataAvailable: true,
                preparationAvailable: true,
                curveNames: names
            )
        }

        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot {
            let userSeqs = await sequenceStore.list()
            return AiCurveSequencesReadOnlySnapshot(
                sequences: userSeqs + CurveSequenceCatalog.allPresets,
                localSequencesAvailable: true
            )
        }

        func curveSequenceDocument(id: String) async -> CurveSequenceDocument? {
            if let user = await sequenceStore.find(id: id) {
                return user
            }
            return CurveSequenceCatalog.find(id: id)
        }

        func extractionHistoryEntries() async -> [BrewJournalEntry] {
            await journal.entries()
        }

        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            try await shotStore.loadSamples(id: shotId)
        }

        func validateCurveProposal(
            argumentsJSON: String,
            availableImageIds: Set<String>
        ) async throws -> DomainCustomCurveProposal {
            let catalog = factoryCatalog
            return try await DomainCurveProposalValidator.validate(
                argumentsJSON: argumentsJSON,
                store: curveStore,
                resolveFactory: { id in catalog.curve(id: id) },
                availableImageIds: availableImageIds,
                resolveAdvancedPreset: { id in await self.advancedPresetCurve(id: id) }
            )
        }

        func stageCurveDraftToken(
            proposal: DomainCustomCurveProposal,
            originCurrent: @escaping @Sendable () async -> Bool,
            onCommitted: @escaping @Sendable () async -> Void
        ) async throws -> String? {
            let catalog = factoryCatalog
            return try await draftTokens.putCurve(
                proposal: proposal,
                store: curveStore,
                resolveFactory: { id in catalog.curve(id: id) },
                originCurrent: originCurrent,
                onCommitted: onCommitted,
                resolveAdvancedPreset: { id in await self.advancedPresetCurve(id: id) }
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

    // MARK: - Helpers

    private func makeSandbox(prefix: String) throws -> (URL, StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    private func serializeJSON(_ obj: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
        return try #require(String(data: data, encoding: .utf8))
    }

    private func makeContext(capturedAtMs: Int64 = 1_760_000_000_000) -> AiToolExecutionContext {
        AiToolExecutionContext(
            profile: AiProviderPresetCatalog.defaultDeepSeekProfile(),
            scope: AiReadOnlyToolScope(capturedAtEpochMs: capturedAtMs)
        )
    }

    private func makeSixStageMixedAdvancedDoc(
        id: String = "draft-66666666-6666-4666-8666-666666666666",
        name: String = "六段混合闷蒸曲线",
        temperatureC: Int = 94,
        category: String? = "浅烘"
    ) throws -> CustomCurveDocument {
        let profile = AdvancedCurveProfile(
            stages: [
                .init(name: "快速润粉", action: .flow, targetTenths: 30, exitType: .water, exitValue: 180),
                .init(name: "停泵闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 18, safetyTimeoutSeconds: 30),
                .init(name: "温和建压", action: .pressureConstant, targetTenths: 40, exitType: .weight, exitValue: 200),
                .init(name: "主萃跟随", action: .pressureFollow, targetTenths: 85, exitType: .weight, exitValue: 2200, safetyTimeoutSeconds: 45, safetyWaterMl: 90),
                .init(name: "尾段降压", action: .pressureConstant, targetTenths: 55, exitType: .weight, exitValue: 3200),
                .init(name: "定流收尾", action: .flow, targetTenths: 16, exitType: .weight, exitValue: 4000),
            ],
            compensationHundredthsGram: -120
        )
        let doc = CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: .pressure,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: category,
            advancedProfile: profile
        )
        try doc.validate()
        return doc
    }

    private func makeTwentyStageCjkAdvancedDoc(
        id: String = "draft-20202020-2020-4020-8020-202020202020"
    ) throws -> CustomCurveDocument {
        var stages: [AdvancedCurveProfile.Stage] = []
        for idx in 0..<20 {
            let stageName = "浅烘花香超长测试阶段名称标识编号第\(idx + 1)段精细控压变流参数" // <= 40 UTF-16 chars, rich CJK UTF-8 bytes
            if idx == 1 {
                stages.append(.init(
                    name: stageName,
                    action: .bloom,
                    targetTenths: 0,
                    exitType: .time,
                    exitValue: 15,
                    safetyTimeoutSeconds: 28,
                    safetyWaterMl: 20
                ))
            } else if idx % 3 == 0 {
                stages.append(.init(
                    name: stageName,
                    action: .flow,
                    targetTenths: 22,
                    exitType: .weight,
                    exitValue: (idx + 1) * 200,
                    safetyTimeoutSeconds: 40,
                    safetyWaterMl: 60
                ))
            } else if idx % 3 == 1 {
                stages.append(.init(
                    name: stageName,
                    action: .pressureFollow,
                    targetTenths: 75,
                    exitType: .weight,
                    exitValue: (idx + 1) * 200,
                    safetyTimeoutSeconds: 45,
                    safetyWaterMl: 65
                ))
            } else {
                stages.append(.init(
                    name: stageName,
                    action: .pressureConstant,
                    targetTenths: 60,
                    exitType: .weight,
                    exitValue: (idx + 1) * 200,
                    safetyTimeoutSeconds: 35,
                    safetyWaterMl: 55
                ))
            }
        }
        let profile = AdvancedCurveProfile(stages: stages, compensationHundredthsGram: 50)
        let doc = CustomCurveDocument(
            id: id,
            name: "二十段中英混合高级萃取完整压测曲线",
            temperatureC: 93,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: .pressure,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: "浅烘",
            advancedProfile: profile
        )
        try doc.validate()
        return doc
    }

    private func makeLegacySchema3Doc(
        id: String = "draft-33333333-3333-4333-8333-333333333333",
        name: String = "Legacy 9bar"
    ) throws -> CustomCurveDocument {
        let doc = CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                .init(target: 30, waterTenthsMl: 150),
                .init(target: 90, waterTenthsMl: 350),
            ],
            totalWaterLimitMl: 50,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    .init(target: 0, waterTenthsMl: 0),
                    .init(target: 0, waterTenthsMl: 0),
                ]
            ),
            category: "中烘"
        )
        try doc.validate()
        return doc
    }

    private func curveObjectWithoutId(_ doc: CustomCurveDocument) throws -> [String: Any] {
        var obj = try parseJSON(try doc.encode())
        obj.removeValue(forKey: "id")
        return obj
    }

    // MARK: - 1. Full 1–20 Stage Schema 4 Read-Only Projection, Ordering & No Fake Bloom Pressure

    @Test("sixStageMixedAdvancedCurveWithBloomProjectsFullStagesWithoutFakePressureAndRespectsListOrder")
    func sixStageMixedAdvancedCurveWithBloomProjectsFullStagesWithoutFakePressureAndRespectsListOrder() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-proj")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let sixStage = try makeSixStageMixedAdvancedDoc()
        try await ds.curveStore.save(sixStage)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()

        // 1. Verify `curves` returns exact order: custom + advancedPresets + factory
        let res = await registry.execute(
            call: AiToolCall(id: "c1", name: "curves", argumentsJSON: #"{"query":"","limit":10}"#),
            context: ctx
        )
        let root = try parseJSON(res.contentJSON)
        #expect(root["status"] as? String == "available")
        #expect(root["dataOnly"] as? Bool == true)
        let items = try #require(root["items"] as? [[String: Any]])
        #expect(items.count == 9) // 1 custom + 4 advanced presets + 4 factory
        #expect(items[0]["id"] as? String == sixStage.id)
        #expect(items[0]["origin"] as? String == "local")
        #expect(items[1]["id"] as? String == AdvancedCurveCatalog.idClassic9To6)
        #expect(items[1]["origin"] as? String == "advanced_preset")
        #expect(items[2]["origin"] as? String == "advanced_preset")
        #expect(items[3]["origin"] as? String == "advanced_preset")
        #expect(items[4]["origin"] as? String == "advanced_preset")
        #expect(items[5]["origin"] as? String == "factory")

        // 2. Verify full 6-stage Schema 4 projection with zero truncation and no fake bloom pressure/flow
        let sixItem = items[0]
        #expect(sixItem["isAdvanced"] as? Bool == true)
        #expect(sixItem["mode"] as? String == "advanced")
        #expect((sixItem["stageCount"] as? NSNumber)?.intValue == 6)
        #expect((sixItem["targetWeightGrams"] as? NSNumber)?.doubleValue == 40.0)

        let recipe = try #require(sixItem["recipe"] as? [String: Any])
        #expect(recipe["valueKind"] as? String == "recipe_settings_not_live_readings")
        #expect(recipe["mode"] as? String == "advanced")
        #expect((recipe["schema"] as? NSNumber)?.intValue == 4)
        #expect(recipe["controlMode"] as? String == "mixed")
        #expect(recipe["requiresScale"] as? Bool == true)
        #expect((recipe["weightCompensationGrams"] as? NSNumber)?.doubleValue == -1.2)
        #expect((recipe["totalSafetyWaterBudgetMl"] as? NSNumber)?.intValue == sixStage.advancedProfile?.totalSafetyWaterBudgetMl)

        let stages = try #require(recipe["stages"] as? [[String: Any]])
        #expect(stages.count == 6)

        // Stage 1: flow + water exit
        #expect((stages[0]["index"] as? NSNumber)?.intValue == 1)
        #expect(stages[0]["name"] as? String == "快速润粉")
        #expect(stages[0]["action"] as? String == "flow")
        #expect((stages[0]["targetMlPerSecond"] as? NSNumber)?.doubleValue == 3.0)
        #expect(stages[0]["targetBar"] == nil)
        #expect(stages[0]["exitType"] as? String == "water")
        #expect((stages[0]["exitWaterMl"] as? NSNumber)?.doubleValue == 18.0)
        #expect(stages[0]["safetyTimeoutSeconds"] == nil)
        #expect(stages[0]["safetyWaterMl"] == nil)
        #expect((stages[0]["effectiveSafetyTimeoutSeconds"] as? NSNumber)?.intValue != nil)
        #expect((stages[0]["effectiveSafetyWaterMl"] as? NSNumber)?.intValue != nil)

        // Stage 2: bloom + time exit — MUST NEVER emit targetBar or targetMlPerSecond!
        #expect((stages[1]["index"] as? NSNumber)?.intValue == 2)
        #expect(stages[1]["action"] as? String == "bloom")
        #expect(stages[1]["targetBar"] == nil)
        #expect(stages[1]["targetMlPerSecond"] == nil)
        #expect(stages[1]["exitType"] as? String == "time")
        #expect((stages[1]["exitTimeSeconds"] as? NSNumber)?.intValue == 18)
        #expect((stages[1]["safetyTimeoutSeconds"] as? NSNumber)?.intValue == 30)
        #expect((stages[1]["effectiveSafetyTimeoutSeconds"] as? NSNumber)?.intValue == 30)

        // Stage 4: pressure_follow + weight + explicit safety overrides
        #expect((stages[3]["index"] as? NSNumber)?.intValue == 4)
        #expect(stages[3]["action"] as? String == "pressure_follow")
        #expect((stages[3]["targetBar"] as? NSNumber)?.doubleValue == 8.5)
        #expect(stages[3]["targetMlPerSecond"] == nil)
        #expect(stages[3]["exitType"] as? String == "weight")
        #expect((stages[3]["exitWeightGrams"] as? NSNumber)?.doubleValue == 22.0)
        #expect((stages[3]["safetyTimeoutSeconds"] as? NSNumber)?.intValue == 45)
        #expect((stages[3]["safetyWaterMl"] as? NSNumber)?.intValue == 90)

        // 3. Verify pure bloom / pure flow / pure pressure controlMode classification
        let bloomOnly = CustomCurveDocument(
            id: "draft-bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
            name: "Pure Bloom Soak",
            temperatureC: 92,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [CustomCurveDocument.Stage(target: 10, waterTenthsMl: 150)],
            totalWaterLimitMl: 30,
            advancedProfile: AdvancedCurveProfile(stages: [
                .init(name: "闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 20),
            ])
        )
        let bloomJSON = DomainReadOnlyQuery.curves(rows: [DomainReadOnlyQuery.fromDocument(bloomOnly)], query: "", offset: 0, limit: 10)
        let bloomItem = try #require((try parseJSON(bloomJSON)["items"] as? [[String: Any]])?.first)
        let bloomRecipe = try #require(bloomItem["recipe"] as? [String: Any])
        #expect(bloomRecipe["controlMode"] as? String == "bloom")
        #expect(bloomRecipe["requiresScale"] as? Bool == false)
        #expect(bloomItem["targetWeightGrams"] is NSNull)
        let bloomStage = try #require((bloomRecipe["stages"] as? [[String: Any]])?.first)
        #expect(bloomStage["targetBar"] == nil)
        #expect(bloomStage["targetMlPerSecond"] == nil)

        // 4. Verify machine_context presetSlots resolves adv-preset-* as kind="advanced_preset"
        let ctxRes = await registry.execute(call: AiToolCall(id: "mc1", name: "machine_context", argumentsJSON: "{}"), context: ctx)
        let mcRoot = try parseJSON(ctxRes.contentJSON)
        let slots = try #require(mcRoot["presetSlots"] as? [[String: Any]])
        let slotA = try #require(slots.first(where: { ($0["slot"] as? NSNumber)?.intValue == 1 }))
        #expect(slotA["curveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(slotA["kind"] as? String == "advanced_preset")
        #expect((slotA["name"] as? String)?.isEmpty == false)

        // 5. Verify extraction_history resolves curveName for adv-preset-* even when curveDisplayNames is empty
        let shotEntry = BrewJournalEntry(
            observation: BrewJournalObservation(
                id: "shot-adv-1",
                curveId: AdvancedCurveCatalog.idBlooming,
                startedAtMs: 1_760_000_000_000,
                endedAtMs: 1_760_000_038_000,
                elapsedMs: 38_000,
                status: .ended,
                reason: "STAGE_COMPLETE",
                weightHundredthsGram: 4500,
                slot: 7
            ),
            notes: BrewJournalNotes()
        )
        let histJSON = DomainReadOnlyQuery.extractionHistory(entries: [shotEntry])
        let histItem = try #require((try parseJSON(histJSON)["items"] as? [[String: Any]])?.first)
        #expect(histItem["curveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(histItem["curveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)
        #expect(histItem["stopReason"] as? String == "STAGE_COMPLETE")
    }

    // MARK: - 2. custom_curve_document for Schema 4 draft-* & adv-preset-* copyTemplate

    @Test("customCurveDocumentSupportsSchema4DraftAndAdvancedPresetReadOnlyCopyTemplate")
    func customCurveDocumentSupportsSchema4DraftAndAdvancedPresetReadOnlyCopyTemplate() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-doc")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let advDoc = try makeSixStageMixedAdvancedDoc()
        let legacyDoc = try makeLegacySchema3Doc()
        try await ds.curveStore.save(advDoc)
        try await ds.curveStore.save(legacyDoc)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()

        // Schema 4 draft-* includes isAdvanced: true
        let draftAdvRes = await registry.execute(
            call: AiToolCall(id: "d1", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(advDoc.id)"}"#),
            context: ctx
        )
        let draftAdvRoot = try parseJSON(draftAdvRes.contentJSON)
        #expect(draftAdvRoot["status"] as? String == "available")
        #expect(draftAdvRoot["origin"] as? String == "local")
        #expect(draftAdvRoot["isAdvanced"] as? Bool == true)
        #expect(draftAdvRoot["dataOnly"] as? Bool == true)
        let rawDoc = try #require(draftAdvRoot["document"] as? [String: Any])
        #expect((rawDoc["schema"] as? NSNumber)?.intValue == 4)
        #expect(rawDoc["advancedProfile"] != nil)

        // Legacy Schema 3 draft-* stays backward compatible (no isAdvanced flag)
        let draftLegacyRes = await registry.execute(
            call: AiToolCall(id: "d2", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(legacyDoc.id)"}"#),
            context: ctx
        )
        let draftLegacyRoot = try parseJSON(draftLegacyRes.contentJSON)
        #expect(draftLegacyRoot["status"] as? String == "available")
        #expect(draftLegacyRoot["origin"] as? String == "local")
        #expect(draftLegacyRoot["isAdvanced"] == nil)

        // Built-in adv-preset-* returns origin="advanced_preset", readOnly=true, isAdvanced=true, sourceFingerprint, copyTemplate without id
        let presetRes = await registry.execute(
            call: AiToolCall(id: "d3", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(AdvancedCurveCatalog.idBlooming)"}"#),
            context: ctx
        )
        let presetRoot = try parseJSON(presetRes.contentJSON)
        #expect(presetRoot["status"] as? String == "available")
        #expect(presetRoot["origin"] as? String == "advanced_preset")
        #expect(presetRoot["readOnly"] as? Bool == true)
        #expect(presetRoot["isAdvanced"] as? Bool == true)
        #expect(presetRoot["sourceId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(presetRoot["dataOnly"] as? Bool == true)
        let presetDoc = try #require(await ds.advancedPresetCurve(id: AdvancedCurveCatalog.idBlooming))
        #expect(presetRoot["sourceFingerprint"] as? String == (try CustomCurveFingerprint.of(presetDoc)))
        let copyTemplate = try #require(presetRoot["copyTemplate"] as? [String: Any])
        #expect(copyTemplate["id"] == nil)
        #expect((copyTemplate["schema"] as? NSNumber)?.intValue == 4)
        #expect(copyTemplate["advancedProfile"] != nil)
        #expect(await registry.proposals.hasSeenCurve(AdvancedCurveCatalog.idBlooming))

        // Unknown valid-format preset -> unavailable; malformed ID -> invalid_arguments
        let unknownRes = await AiCurveDetail.read(id: "adv-preset-not-in-catalog", dataSource: ds)
        #expect((try parseJSON(unknownRes))["status"] as? String == "unavailable")
        let badRes = await AiCurveDetail.read(id: "adv-preset-BAD_ID", dataSource: ds)
        #expect((try parseJSON(badRes))["status"] as? String == "invalid_arguments")
    }

    // MARK: - 3. 20-Stage CJK Schema 4 Curve Fits Widened 32 KiB / 36 KiB Limits

    @Test("twentyStageSchema4WithCjkStageNamesPassesReadOnlyAndProposalByteLimits")
    func twentyStageSchema4WithCjkStageNamesPassesReadOnlyAndProposalByteLimits() async throws {
        #expect(DomainReadOnlyQuery.maxCurveDocumentBytes == 32_768)
        #expect(DomainCurveProposalValidator.maxCurvePayloadBytes == 32 * 1_024)
        #expect(DomainCurveProposalValidator.maxArgumentBytes == 36 * 1_024)

        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-20stg")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let doc20 = try makeTwentyStageCjkAdvancedDoc()
        let encodedBytes = try doc20.encode().utf8.count
        #expect(encodedBytes > 3_500 && encodedBytes <= DomainReadOnlyQuery.maxCurveDocumentBytes)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()

        // Propose creating the 20-stage CJK curve
        let createArgs = try serializeJSON([
            "operation": "create",
            "curve": try curveObjectWithoutId(doc20),
        ])
        let createRes = await registry.execute(
            call: AiToolCall(id: "p20-create", name: "propose_custom_curve", argumentsJSON: createArgs),
            context: ctx
        )
        #expect(createRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let pending = try #require(await registry.proposals.snapshot().pendingCurve)
        #expect(pending.proposal.after.advancedProfile?.stages.count == 20)
        let token = try #require(pending.draftToken)
        let saved20 = try await draftTokens.saveCurve(token: token, edited: pending.proposal.after, store: ds.curveStore)

        // Read back via custom_curve_document and curves
        let detailRes = await registry.execute(
            call: AiToolCall(id: "r20-doc", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(saved20.id)"}"#),
            context: ctx
        )
        let detailRoot = try parseJSON(detailRes.contentJSON)
        #expect(detailRoot["status"] as? String == "available")
        #expect(detailRoot["isAdvanced"] as? Bool == true)

        let listRes = await registry.execute(
            call: AiToolCall(id: "r20-list", name: "curves", argumentsJSON: #"{"query":"二十段","limit":10}"#),
            context: ctx
        )
        let listRoot = try parseJSON(listRes.contentJSON)
        let listItems = try #require(listRoot["items"] as? [[String: Any]])
        #expect(listItems.count == 1)
        let listRecipe = try #require(listItems[0]["recipe"] as? [String: Any])
        #expect((listRecipe["stages"] as? [[String: Any]])?.count == 20)

        // Meta rename & delete cards also handle 20-stage CJK expectedDocumentJSON cleanly
        let metaRes = await registry.execute(
            call: AiToolCall(id: "p20-meta", name: "propose_curve_meta", argumentsJSON: #"{"curveId":"\#(saved20.id)","name":"二十段压测改名","category":"中烘"}"#),
            context: ctx
        )
        #expect(metaRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let metaCard = try #require(await registry.proposals.snapshot().pendingActions.first?.card)
        let decodedMeta = try DomainActionCard.decode(try metaCard.encode()).curveMetaProposal()
        #expect(try decodedMeta?.updatedDocument().advancedProfile?.stages.count == 20)
    }

    // MARK: - 4. Anti-Degradation Write Guard & Dual-Scale Hot-Switch Validation

    @Test("antiDegradationBlocksLegacyOverwriteOfSchema4AndPermitsFlowFirstStageAdvancedReplace")
    func antiDegradationBlocksLegacyOverwriteOfSchema4AndPermitsFlowFirstStageAdvancedReplace() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-antidowngrade")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let existingAdv = try makeSixStageMixedAdvancedDoc()
        try await ds.curveStore.save(existingAdv)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()
        _ = await registry.execute(
            call: AiToolCall(id: "r1", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(existingAdv.id)"}"#),
            context: ctx
        )

        // A. Attempt legacy Schema 1 overwrite -> MUST reject with message containing "schema 4"
        let legacySchema1Obj: [String: Any] = [
            "schema": 1,
            "kind": "openhoyi.local-curve",
            "name": "Downgraded Legacy",
            "temperatureC": 93,
            "targetHundredthsGram": 3600,
            "controlMode": "pressure",
            "stages": [
                ["target": 30, "waterTenthsMl": 150],
                ["target": 90, "waterTenthsMl": 350],
            ],
        ]
        let downgrade1Args = try serializeJSON([
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": legacySchema1Obj,
        ])
        let downgrade1Res = await registry.execute(
            call: AiToolCall(id: "bad-s1", name: "propose_custom_curve", argumentsJSON: downgrade1Args),
            context: ctx
        )
        #expect(downgrade1Res.isError == true)
        let downgrade1Root = try parseJSON(downgrade1Res.contentJSON)
        #expect(downgrade1Root["status"] as? String == "invalid_arguments")
        let err1 = try #require(downgrade1Root["error"] as? String)
        #expect(err1.lowercased().contains("schema 4"))

        // B. Attempt legacy Schema 3 overwrite -> also rejected with "schema 4"
        let legacy3 = try makeLegacySchema3Doc(id: existingAdv.id, name: "Downgraded S3")
        let downgrade3Args = try serializeJSON([
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": try curveObjectWithoutId(legacy3),
        ])
        let downgrade3Res = await registry.execute(
            call: AiToolCall(id: "bad-s3", name: "propose_custom_curve", argumentsJSON: downgrade3Args),
            context: ctx
        )
        #expect(downgrade3Res.isError == true)
        #expect(((try parseJSON(downgrade3Res.contentJSON))["error"] as? String)?.lowercased().contains("schema 4") == true)

        // C. Valid Schema 4 replace whose Stage 0 is `.flow` (would fail legacy CustomPressureStartPolicy!) -> SUCCEEDS
        let flowFirstAdv = CustomCurveDocument(
            id: existingAdv.id,
            name: "定流首段高级替换",
            temperatureC: 94,
            targetHundredthsGram: 4200,
            controlMode: .flow,
            stages: [
                .init(target: 28, waterTenthsMl: 200),
                .init(target: 10, waterTenthsMl: 150),
                .init(target: 20, waterTenthsMl: 950),
            ],
            totalWaterLimitMl: 130,
            category: "浅烘",
            advancedProfile: AdvancedCurveProfile(
                stages: [
                    .init(name: "定流润粉", action: .flow, targetTenths: 28, exitType: .water, exitValue: 200),
                    .init(name: "停泵闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 16),
                    .init(name: "恒流主萃", action: .flow, targetTenths: 20, exitType: .weight, exitValue: 4200),
                ],
                compensationHundredthsGram: 0
            )
        )
        let goodReplaceArgs = try serializeJSON([
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": try curveObjectWithoutId(flowFirstAdv),
        ])
        let goodRes = await registry.execute(
            call: AiToolCall(id: "ok-s4", name: "propose_custom_curve", argumentsJSON: goodReplaceArgs),
            context: ctx
        )
        #expect(goodRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pending = try #require(await registry.proposals.snapshot().pendingCurve)
        #expect(pending.proposal.inboxSummary() == "94°C · advanced · 3 stages")

        // D. Defense-in-depth: verifyAndSave also blocks downgrading Schema 4 to legacy
        await #expect(throws: DomainProposalValidationError.self) {
            try await DomainCurveProposalValidator.verifyAndSave(
                proposal: pending.proposal,
                edited: legacy3,
                store: ds.curveStore
            )
        }

        // E. Saving the valid Schema 4 replacement via DomainEditorDraftTokens succeeds
        let token = try #require(pending.draftToken)
        let saved = try await draftTokens.saveCurve(token: token, edited: pending.proposal.after, store: ds.curveStore)
        #expect(saved.isAdvancedMode == true)
        #expect(saved.advancedProfile?.stages.first?.action == .flow)
    }

    // MARK: - 5. copy_from_factory from adv-preset-* & Draft Token Fingerprint Validation

    @Test("copyFromFactoryFromAdvancedPresetStagesTokenWithoutStaleRevisionAndVerifiesFingerprint")
    func copyFromFactoryFromAdvancedPresetStagesTokenWithoutStaleRevisionAndVerifiesFingerprint() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-copy")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()

        // 1. Read adv-preset-blooming via custom_curve_document
        let presetRes = await registry.execute(
            call: AiToolCall(id: "r-preset", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(AdvancedCurveCatalog.idBlooming)"}"#),
            context: ctx
        )
        let presetRoot = try parseJSON(presetRes.contentJSON)
        let sourceFingerprint = try #require(presetRoot["sourceFingerprint"] as? String)
        var copyTemplate = try #require(presetRoot["copyTemplate"] as? [String: Any])
        copyTemplate["name"] = "我的长闷蒸改版"
        copyTemplate["temperatureC"] = 95

        // 2. Propose copy_from_factory with sourceId = adv-preset-blooming
        let copyArgs = try serializeJSON([
            "operation": "copy_from_factory",
            "sourceId": AdvancedCurveCatalog.idBlooming,
            "curve": copyTemplate,
        ])
        let copyRes = await registry.execute(
            call: AiToolCall(id: "p-copy", name: "propose_custom_curve", argumentsJSON: copyArgs),
            context: ctx
        )
        #expect(copyRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pending = try #require(await registry.proposals.snapshot().pendingCurve)
        #expect(pending.proposal.operation == .copyFromFactory)
        #expect(pending.proposal.factorySourceId == AdvancedCurveCatalog.idBlooming)
        #expect(pending.proposal.factorySourceTag == "advanced-preset")
        #expect(pending.proposal.factorySourceFingerprint == sourceFingerprint)
        let token = try #require(pending.draftToken)
        #expect(await draftTokens.isCurveAvailable(token: token) == true)

        // 3. Stale preset fingerprint check invalidates token availability
        let mutatedSpec = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming))
        var mutatedProfile = mutatedSpec.profile
        mutatedProfile.compensationHundredthsGram = 50
        let mutatedPreset = CustomCurveDocument(
            id: mutatedSpec.id,
            name: mutatedSpec.nameZh,
            temperatureC: mutatedSpec.temperatureC,
            targetHundredthsGram: mutatedProfile.finalTargetWeightHundredthsGram,
            controlMode: .flow,
            stages: mutatedProfile.legacySummaryStages(),
            totalWaterLimitMl: mutatedProfile.totalSafetyWaterBudgetMl,
            category: mutatedSpec.category,
            advancedProfile: mutatedProfile
        )
        await ds.setAdvancedPresetOverrides([mutatedPreset.id: mutatedPreset])
        #expect(await draftTokens.isCurveAvailable(token: token) == false)

        // 4. Restore catalog and save cleanly as a new draft-* Schema 4 curve
        await ds.setAdvancedPresetOverrides(nil)
        #expect(await draftTokens.isCurveAvailable(token: token) == true)
        let saved = try await draftTokens.saveCurve(token: token, edited: pending.proposal.after, store: ds.curveStore)
        #expect(DomainProposalTextPolicy.isValidDraftCurveId(saved.id))
        #expect(saved.isAdvancedMode == true)
        #expect(saved.temperatureC == 95)
        #expect(saved.name == "我的长闷蒸改版")
    }

    // MARK: - 6. propose_curve_meta Preserves advancedProfile & Delete Rejects adv-preset-*

    @Test("curveMetaPreservesAdvancedProfileAndRejectsBuiltInPresetsAndDeleteRejectsAdvPreset")
    func curveMetaPreservesAdvancedProfileAndRejectsBuiltInPresetsAndDeleteRejectsAdvPreset() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-meta-del")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let advDoc = try makeSixStageMixedAdvancedDoc()
        try await ds.curveStore.save(advDoc)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()
        _ = await registry.execute(call: AiToolCall(id: "r1", name: "curves", argumentsJSON: #"{"limit":10}"#), context: ctx)

        // 1. propose_curve_meta on Schema 4 draft-* preserves advancedProfile verbatim
        let metaRes = await registry.execute(
            call: AiToolCall(
                id: "m1",
                name: "propose_curve_meta",
                argumentsJSON: #"{"curveId":"\#(advDoc.id)","name":"水洗花香六段","category":"中烘"}"#
            ),
            context: ctx
        )
        #expect(metaRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let stagedMeta = try #require(await registry.proposals.snapshot().pendingActions.first)
        guard case .curveMeta(let metaProposal) = stagedMeta.typedProposal else {
            Issue.record("Expected curveMeta proposal")
            return
        }
        let updated = try metaProposal.updatedDocument()
        #expect(updated.id == advDoc.id)
        #expect(updated.name == "水洗花香六段")
        #expect(updated.category == "中烘")
        #expect(updated.isAdvancedMode == true)
        #expect(updated.advancedProfile == advDoc.advancedProfile)

        // 2. propose_curve_meta on adv-preset-* is rejected
        let metaPresetRes = await registry.execute(
            call: AiToolCall(
                id: "m2",
                name: "propose_curve_meta",
                argumentsJSON: #"{"curveId":"\#(AdvancedCurveCatalog.idTurbo)","name":"Rename Preset"}"#
            ),
            context: ctx
        )
        #expect(metaPresetRes.isError == true)
        #expect((try parseJSON(metaPresetRes.contentJSON))["status"] as? String == "invalid_arguments")

        // 3. propose_delete_curve_or_sequence on adv-preset-* is explicitly rejected
        let delPresetRes = await registry.execute(
            call: AiToolCall(
                id: "del1",
                name: "propose_delete_curve_or_sequence",
                argumentsJSON: #"{"id":"\#(AdvancedCurveCatalog.idTurbo)"}"#
            ),
            context: ctx
        )
        #expect(delPresetRes.isError == true)
        let delPresetRoot = try parseJSON(delPresetRes.contentJSON)
        #expect(delPresetRoot["status"] as? String == "invalid_arguments")
        #expect((delPresetRoot["error"] as? String)?.contains("Built-in advanced preset curves cannot be deleted") == true)

        // 4. propose_delete_curve_or_sequence on user Schema 4 draft-* succeeds
        let delUserRes = await registry.execute(
            call: AiToolCall(
                id: "del2",
                name: "propose_delete_curve_or_sequence",
                argumentsJSON: #"{"id":"\#(advDoc.id)"}"#
            ),
            context: ctx
        )
        #expect(delUserRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
    }

    // MARK: - 7. Preset Slot & Bean Binding Allow adv-preset-*; Curve Sequence Rejects Advanced Curves

    @Test("presetSlotAndBeanEntryAllowAdvPresetWhileCurveSequenceRejectsAdvancedCurves")
    func presetSlotAndBeanEntryAllowAdvPresetWhileCurveSequenceRejectsAdvancedCurves() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-bind-seq")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let advDoc = try makeSixStageMixedAdvancedDoc()
        let legacyDoc = try makeLegacySchema3Doc()
        try await ds.curveStore.save(advDoc)
        try await ds.curveStore.save(legacyDoc)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()
        _ = await registry.execute(call: AiToolCall(id: "r1", name: "curves", argumentsJSON: #"{"limit":10}"#), context: ctx)

        // 1. propose_preset_slot allows adv-preset-*
        let slotRes = await registry.execute(
            call: AiToolCall(
                id: "slot1",
                name: "propose_preset_slot",
                argumentsJSON: #"{"slot":"C","curveId":"\#(AdvancedCurveCatalog.idClassic9To6)"}"#
            ),
            context: ctx
        )
        #expect(slotRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let slotAction = try #require(await registry.proposals.snapshot().pendingActions.last)
        guard case .presetSlot(let slotProposal) = slotAction.typedProposal else {
            Issue.record("Expected presetSlot proposal")
            return
        }
        #expect(slotProposal.slot == 3)
        #expect(slotProposal.afterCurveId == AdvancedCurveCatalog.idClassic9To6)
        #expect(slotProposal.afterCurveName?.isEmpty == false)

        // 2. propose_bean_entry allows defaultCurveId = adv-preset-*
        let beanRes = await registry.execute(
            call: AiToolCall(
                id: "bean1",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"create_bean_batch","beanName":"瑰夏水洗","initialGrams":200,"defaultCurveId":"\#(AdvancedCurveCatalog.idBlooming)"}"#
            ),
            context: ctx
        )
        #expect(beanRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        let beanAction = try #require(await registry.proposals.snapshot().pendingActions.last)
        guard case .bean(let beanProposal) = beanAction.typedProposal else {
            Issue.record("Expected bean proposal")
            return
        }
        #expect(beanProposal.defaultCurveId == AdvancedCurveCatalog.idBlooming)

        // 3. propose_curve_sequence rejects adv-preset-* sourceCurveId
        let seqWithAdvPresetArgs = try serializeJSON([
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Invalid Adv Preset Seq",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": AdvancedCurveCatalog.idTurbo,
                        "stepName": "Bad Step",
                        "curve": try parseJSON(try legacyDoc.encode()),
                        "repeatCount": 1,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ] as [String: Any],
        ])
        let seqBadPresetRes = await registry.execute(
            call: AiToolCall(id: "seq1", name: "propose_curve_sequence", argumentsJSON: seqWithAdvPresetArgs),
            context: ctx
        )
        #expect(seqBadPresetRes.isError == true)
        #expect((try parseJSON(seqBadPresetRes.contentJSON))["status"] as? String == "invalid_arguments")

        // 4. propose_curve_sequence rejects embedded Schema 4 isAdvancedMode curve
        let seqWithSchema4Args = try serializeJSON([
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Invalid Schema 4 Seq",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": advDoc.id,
                        "stepName": "Bad S4 Step",
                        "curve": try parseJSON(try advDoc.encode()),
                        "repeatCount": 1,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ] as [String: Any],
        ])
        let seqBadS4Res = await registry.execute(
            call: AiToolCall(id: "seq2", name: "propose_curve_sequence", argumentsJSON: seqWithSchema4Args),
            context: ctx
        )
        #expect(seqBadS4Res.isError == true)
        #expect((try parseJSON(seqBadS4Res.contentJSON))["status"] as? String == "invalid_arguments")
    }

    // MARK: - 8. AiCurveCard, AiCurveCardCollector expectedOrigin, & Full 1–20 Stage Summary/Diff

    @Test("aiCurveCardAndCollectorSupportAdvancedPresetExpectedOriginAndFullStageDiffSummary")
    func aiCurveCardAndCollectorSupportAdvancedPresetExpectedOriginAndFullStageDiffSummary() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "ai-adv-cards")
        defer { try? FileManager.default.removeItem(at: base) }

        let draftTokens = DomainEditorDraftTokens()
        let ds = try AdvancedCurvesFixture(sandbox: sandbox, draftTokens: draftTokens)
        let sixStage = try makeSixStageMixedAdvancedDoc()
        try await ds.curveStore.save(sixStage)

        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeContext()
        await registry.beginTurn()
        _ = await registry.execute(call: AiToolCall(id: "r1", name: "curves", argumentsJSON: #"{"limit":10}"#), context: ctx)

        // Present both 6-stage local advanced curve & built-in adv-preset-blooming
        let presentArgs = """
        {"cards":[{"curveId":"\(sixStage.id)","reason":"六段混合高级推荐"},{"curveId":"\(AdvancedCurveCatalog.idBlooming)","reason":"浅烘长闷蒸预设"}]}
        """
        let presentRes = await registry.execute(
            call: AiToolCall(id: "p1", name: "present_curve_cards", argumentsJSON: presentArgs),
            context: ctx
        )
        let presentRoot = try parseJSON(presentRes.contentJSON)
        #expect(presentRoot["status"] as? String == "presented")
        #expect((presentRoot["count"] as? NSNumber)?.intValue == 2)
        #expect(presentRoot["writes"] as? Bool == false)

        let cards = await registry.curveCardCollector.currentPresentedCards()
        #expect(cards.count == 2)

        // Local 6-stage advanced card
        #expect(cards[0].origin == "local")
        #expect(cards[0].source == .local)
        #expect(cards[0].isAdvanced == true)
        #expect(cards[0].stageCount == 6)
        #expect(cards[0].stages.count == 6)
        #expect(cards[0].stages[1].controlMode == "bloom")
        #expect(cards[0].stages[1].target == nil)
        #expect(cards[0].badgeLabel(localeIsZh: true) == "高级 · 自定义")
        #expect(cards[0].badgeLabel(localeIsZh: false) == "Advanced · custom")
        #expect(cards[0].headerSubtitle(localeIsZh: true) == "94 °C · 6 段 · 40.0 g")
        #expect(cards[0].headerSubtitle(localeIsZh: false) == "94 °C · 6 stages · 40.0 g")

        // Built-in advanced preset card
        #expect(cards[1].origin == "advanced_preset")
        #expect(cards[1].source == .advancedPreset)
        #expect(cards[1].isAdvanced == true)
        #expect(cards[1].stageCount == 4)
        #expect(cards[1].stages[1].controlMode == "bloom")
        #expect(cards[1].stages[1].target == nil)
        #expect(cards[1].badgeLabel(localeIsZh: true) == "高级 · 预设")
        #expect(cards[1].badgeLabel(localeIsZh: false) == "Advanced · preset")

        // Backward-compatible decoding when legacy persisted JSON omits `isAdvanced`
        let legacyCardJSON = """
        {"id":"adv-preset-turbo","name":"Turbo","origin":"advanced_preset","temperatureC":92,"targetWeightGrams":48.0,"stageCount":2,"totalWaterLimitMl":100,"stages":[],"reason":null,"fingerprint":"abc"}
        """
        let decodedLegacyCard = try JSONDecoder().decode(AiCurveRecommendationCard.self, from: Data(legacyCardJSON.utf8))
        #expect(decodedLegacyCard.isAdvanced == true)
        #expect(decodedLegacyCard.source == .advancedPreset)

        // Collector rejects spoofed origin for adv-preset-* (expectedOrigin = "advanced_preset")
        #expect(AiCurveCardCollector.expectedOrigin(forCurveId: AdvancedCurveCatalog.idBlooming) == "advanced_preset")
        #expect(AiCurveCardCollector.expectedOrigin(forCurveId: "factory-v3-001") == "factory")
        #expect(AiCurveCardCollector.expectedOrigin(forCurveId: sixStage.id) == "local")

        let spoofCollector = AiCurveCardCollector()
        let presetDoc = try #require(await ds.advancedPresetCurve(id: AdvancedCurveCatalog.idBlooming))
        let realSummary = DomainReadOnlyQuery.fromDocument(presetDoc)
        let spoofedSummary = DomainReadOnlyQuery.CurveSummary(
            id: realSummary.id,
            name: realSummary.name,
            origin: "local", // Spoofed!
            temperatureC: realSummary.temperatureC,
            targetWeightGrams: realSummary.targetWeightGrams,
            stageCount: realSummary.stageCount,
            recipe: realSummary.recipe,
            isAdvanced: true,
            advancedRecipe: realSummary.advancedRecipe
        )
        await spoofCollector.recordCandidates([spoofedSummary])
        let spoofRes = await spoofCollector.present(
            argumentsJSON: #"{"cards":[{"curveId":"\#(AdvancedCurveCatalog.idBlooming)"}]}"#,
            verifyLiveSummary: { _ in spoofedSummary }
        )
        #expect((try parseJSON(spoofRes))["status"] as? String == "stale_candidate")

        // Structured AiCurveCard invariants
        let recCard = try AiCurveCard.recommendation(advancedPreset: presetDoc)
        #expect(recCard.source == .advancedPreset)
        #expect(recCard.badgeLabel(localeIsZh: true) == "高级 · 预设")
        #expect(recCard.badgeLabel(localeIsZh: false) == "Advanced · preset")

        // Reject advanced-preset card with non-recommendation kind or before/factorySource
        #expect(throws: DomainProposalValidationError.self) {
            _ = try AiCurveCard(
                kind: .replace,
                source: .advancedPreset,
                curveId: presetDoc.id,
                name: presetDoc.name,
                document: presetDoc,
                before: presetDoc
            )
        }
        // COPY_FACTORY accepts factorySource with .advancedPreset
        let copySource = try AiCurveCardFactorySource(
            source: .advancedPreset,
            id: presetDoc.id,
            fingerprint: try CustomCurveFingerprint.of(presetDoc)
        )
        let copyCard = try AiCurveCard(
            kind: .copyFactory,
            source: .local,
            curveId: sixStage.id,
            name: sixStage.name,
            document: sixStage,
            before: try CustomCurveDocument.fromAdvancedPreset(presetDoc, id: sixStage.id),
            factorySource: copySource
        )
        #expect(copyCard.factorySource?.source == .advancedPreset)

        // Full 6-stage presentation & diff (unchanged stages omitted, bloom never prints bar or ml/s)
        let zhLines = AiCurveWritePresentation.recipeLines(for: sixStage, localeIsZh: true)
        let enLines = AiCurveWritePresentation.recipeLines(for: sixStage, localeIsZh: false)
        #expect(zhLines.count == 6)
        #expect(enLines.count == 6)
        #expect(zhLines[1].contains("闷蒸（停泵）"))
        #expect(!zhLines[1].contains("bar") && !zhLines[1].contains("ml/s"))
        #expect(zhLines[1].contains("[超时 30s]"))
        #expect(zhLines[3].contains("跟随压 8.5 bar") && zhLines[3].contains("[超时 45s, 限水 90ml]"))
        #expect(enLines[1].contains("Bloom (pump off)"))
        #expect(!enLines[1].contains("bar") && !enLines[1].contains("ml/s"))

        // Modify only stage 5 & compensation -> diff emits compensation + Stage 5 ONLY (stages 1..4 & 6 omitted)
        var modifiedProfile = try #require(sixStage.advancedProfile)
        modifiedProfile.compensationHundredthsGram = -80
        modifiedProfile.stages[4].targetTenths = 50
        let modifiedSix = CustomCurveDocument(
            id: sixStage.id,
            name: sixStage.name,
            temperatureC: sixStage.temperatureC,
            targetHundredthsGram: modifiedProfile.finalTargetWeightHundredthsGram,
            controlMode: sixStage.controlMode,
            stages: modifiedProfile.legacySummaryStages(),
            totalWaterLimitMl: modifiedProfile.totalSafetyWaterBudgetMl,
            category: sixStage.category,
            advancedProfile: modifiedProfile
        )
        let diffs = AiCurveRecipeChanges.from(before: sixStage, after: modifiedSix, localeIsZh: false)
        let labels = diffs.map(\.label)
        #expect(labels.contains("Weight Compensation"))
        #expect(labels.contains("Stage 5"))
        #expect(!labels.contains("Stage 1"))
        #expect(!labels.contains("Stage 2"))
        #expect(!labels.contains("Stage 3"))
        #expect(!labels.contains("Stage 4"))
        #expect(!labels.contains("Stage 6"))
    }

    // MARK: - 9. Bilingual Prompts & Tool Schemas Match Real Serializer Keys 1:1

    @Test("aiPromptTemplatesAndToolSchemasMatchDomainReadOnlyQuerySchema4KeysBilingually")
    func aiPromptTemplatesAndToolSchemasMatchDomainReadOnlyQuerySchema4KeysBilingually() throws {
        let sixStage = try makeSixStageMixedAdvancedDoc()
        let presetDoc = try #require(AdvancedCurveCatalog.builtInDocuments().first(where: { $0.id == AdvancedCurveCatalog.idBlooming }))

        // Serialize real outputs from DomainReadOnlyQuery
        let curvesJSON = DomainReadOnlyQuery.curves(
            rows: [DomainReadOnlyQuery.fromDocument(sixStage), DomainReadOnlyQuery.fromDocument(presetDoc)],
            query: "",
            offset: 0,
            limit: 10
        )
        let curvesRoot = try parseJSON(curvesJSON)
        let sixItem = try #require((curvesRoot["items"] as? [[String: Any]])?.first)
        let sixRecipe = try #require(sixItem["recipe"] as? [String: Any])
        let sixStages = try #require(sixRecipe["stages"] as? [[String: Any]])
        let presetDetailRoot = try parseJSON(
            DomainReadOnlyQuery.advancedPresetCurveDocument(id: presetDoc.id, document: presetDoc)
        )

        let topLevelKeys = Set(sixItem.keys)
        let recipeKeys = Set(sixRecipe.keys)
        let allStageKeys = Set(sixStages.flatMap(\.keys))
        let presetDetailKeys = Set(presetDetailRoot.keys)

        let caps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities
        let zhPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-s4-1", localeIsZh: true)
        let enPrompt = AiPromptTemplates.buildSystemPrompt(capabilities: caps, selectedHistoryId: "shot-s4-1", localeIsZh: false)

        // Verify 1:1 exact keys exist in real serializer AND both ZH/EN prompts
        let requiredKeys: [(String, Set<String>)] = [
            ("isAdvanced", topLevelKeys),
            ("mode", topLevelKeys),
            ("stageCount", topLevelKeys),
            ("valueKind", recipeKeys),
            ("schema", recipeKeys),
            ("controlMode", recipeKeys),
            ("requiresScale", recipeKeys),
            ("weightCompensationGrams", recipeKeys),
            ("totalSafetyWaterBudgetMl", recipeKeys),
            ("stages", recipeKeys),
            ("index", allStageKeys),
            ("name", allStageKeys),
            ("action", allStageKeys),
            ("exitType", allStageKeys),
            ("targetBar", allStageKeys),
            ("targetMlPerSecond", allStageKeys),
            ("exitWeightGrams", allStageKeys),
            ("exitTimeSeconds", allStageKeys),
            ("exitWaterMl", allStageKeys),
            ("effectiveSafetyTimeoutSeconds", allStageKeys),
            ("effectiveSafetyWaterMl", allStageKeys),
            ("safetyTimeoutSeconds", allStageKeys),
            ("safetyWaterMl", allStageKeys),
            ("origin", presetDetailKeys),
            ("readOnly", presetDetailKeys),
            ("sourceId", presetDetailKeys),
            ("sourceFingerprint", presetDetailKeys),
            ("copyTemplate", presetDetailKeys),
        ]

        for (key, serializedSet) in requiredKeys {
            #expect(serializedSet.contains(key), "Serializer missing expected key \(key)")
            #expect(zhPrompt.contains(key), "ZH system prompt missing exact key \(key)")
            #expect(enPrompt.contains(key), "EN system prompt missing exact key \(key)")
        }

        for prompt in [zhPrompt, enPrompt] {
            #expect(prompt.contains("adv-preset-*"))
            #expect(prompt.contains("advanced_preset"))
            #expect(prompt.contains("advancedProfile"))
            #expect(prompt.contains("propose_curve_meta"))
            #expect(prompt.contains("propose_curve_sequence"))
        }

        // Tool declarations expose 24 local / 25 DeepSeek Official (incl. shot_review_dossier) and document Schema 4 + adv-preset-*
        let deepSeekDecls = AiToolRegistry.toolDeclarations(for: caps)
        let localDecls = AiToolRegistry.toolDeclarations(
            for: AiProviderCapabilities(
                supportsVision: true,
                supportsReasoningEffort: true,
                supportsWebSearch: false,
                supportsCloudOcr: false,
                contextWindowTokens: 128_000
            )
        )
        #expect(deepSeekDecls.count == 25)
        #expect(localDecls.count == 24)
        #expect(localDecls.contains(where: { $0.name == AiToolName.shotReviewDossier.rawValue }))

        let byName = Dictionary(uniqueKeysWithValues: localDecls.map { ($0.name, $0) })
        #expect(byName["curves"]?.description.contains("adv-preset-*") == true)
        #expect(byName["custom_curve_document"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_custom_curve"]?.description.contains("schema 4") == true)
        #expect(byName["propose_custom_curve"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_curve_meta"]?.description.contains("advancedProfile") == true)
        #expect(byName["propose_delete_curve_or_sequence"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_preset_slot"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_bean_entry"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_curve_sequence"]?.description.contains("adv-preset-*") == true)
    }
}
