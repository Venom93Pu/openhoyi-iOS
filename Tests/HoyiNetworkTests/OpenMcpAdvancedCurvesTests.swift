import Foundation
import Testing
import HoyiData
import HoyiProtocol
import HoyiSession
@testable import HoyiNetwork

// MARK: - Deterministic Helpers

private final class AdvTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ start: Int64 = 1_760_000_000_000) {
        self.current = start
    }

    func now() -> Int64 {
        lock.withLock { current }
    }

    func advance(by delta: Int64) {
        lock.withLock { current += delta }
    }
}

private final class AdvTestDeviceBridge: HoyiNetworkDeviceBridge, @unchecked Sendable {
    private let lock = NSLock()
    private var contextSnapshot: DomainReadOnlyQuery.MachineContextSnapshot

    init(presetSlots: [DomainReadOnlyQuery.PresetSlotSummary] = []) {
        self.contextSnapshot = DomainReadOnlyQuery.MachineContextSnapshot(
            serviceBound: true,
            connectionStatus: "ready",
            connectionState: "READY",
            settings: nil,
            settingsAgeMs: nil,
            weeklySleep: nil,
            sleepUnconfigured: true,
            alarmBits: 0,
            presetSlots: presetSlots
        )
    }

    func setPresetSlots(_ slots: [DomainReadOnlyQuery.PresetSlotSummary]) {
        lock.withLock {
            contextSnapshot = DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "ready",
                connectionState: "READY",
                settings: nil,
                settingsAgeMs: nil,
                weeklySleep: nil,
                sleepUnconfigured: true,
                alarmBits: 0,
                presetSlots: slots
            )
        }
    }

    func readDeviceSafetySnapshot() async -> McpRawDeviceSafetySnapshot {
        McpRawDeviceSafetySnapshot(nowMonotonicMs: 10_000, serviceAvailable: true, coffeeState: .ready)
    }

    func readStatusAndContextSnapshot() async -> (
        status: DomainReadOnlyQuery.MachineStatusSnapshot,
        scale: DomainReadOnlyQuery.ScaleStatusSnapshot,
        context: DomainReadOnlyQuery.MachineContextSnapshot
    ) {
        let ctx = lock.withLock { contextSnapshot }
        return (
            DomainReadOnlyQuery.MachineStatusSnapshot(
                connectionStatus: "ready",
                connectionState: "READY",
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
                connectionStatus: "ready",
                connectionState: "READY",
                telemetryAgeMs: 80,
                telemetryFresh: true,
                weightGrams: 0.0,
                flowGramsPerSecond: 0.0,
                batteryPercent: 95
            ),
            ctx
        )
    }

    func readLiveTelemetrySourceSnapshot() async -> McpLiveTelemetrySourceSnapshot? { nil }
    func disconnectCoffeeForMcp() async -> Result<Void, McpControlError> { .success(()) }
    func disconnectScaleForMcp() async -> Result<Void, McpControlError> { .success(()) }
    func sleepCoffeeMachineForMcp() async -> Result<String, McpControlError> { .success("WAITING_ASLEEP") }
}

private struct OpenMcpAdvFixture {
    let temp: TempNetworkSandbox
    let clock: AdvTestClock
    let bridge: AdvTestDeviceBridge
    let beanInventory: BeanInventoryStore
    let beanMetadata: BeanMetadataStore
    let beanPreparation: BeanPreparationStore
    let defaultBeanPreference: DefaultBeanPreferenceStore
    let shotHistory: ShotHistoryStore
    let brewJournal: BrewJournalStore
    let shotReviews: ShotReviewAttemptsStore
    let customCurves: CustomCurveStore
    let curveSequences: CurveSequenceStore
    let factoryCatalog: BundledFactoryCurveCatalog
    let eventLog: OpenEventLog
    let proposalInbox: OpenMcpProposalInbox
    let auditLog: OpenMcpAuditLog
    let registry: OpenMcpToolRegistry

    let fullContext = McpCallContext(
        clientId: "adv-mcp-client",
        clientName: "OpenMCP Test Agent",
        grantedScopes: Set(OpenMcpScope.allCases)
    )

    static func make(
        prefix: String = "openmcp-adv",
        presetSlots: [DomainReadOnlyQuery.PresetSlotSummary] = []
    ) async throws -> OpenMcpAdvFixture {
        let temp = try TempNetworkSandbox(mode: .mock, prefix: prefix)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let clock = AdvTestClock(nowMs)
        let bridge = AdvTestDeviceBridge(presetSlots: presetSlots)

        let beanInventory = try BeanInventoryStore(sandbox: temp.sandbox, clock: { clock.now() })
        let beanMetadata = try BeanMetadataStore(sandbox: temp.sandbox, clock: { clock.now() })
        let beanPreparation = try BeanPreparationStore(sandbox: temp.sandbox, clock: { clock.now() })
        let defaultBeanPreference = DefaultBeanPreferenceStore(sandbox: temp.sandbox)
        let shotHistory = try ShotHistoryStore(sandbox: temp.sandbox, nowMs: { clock.now() })
        let brewJournal = try BrewJournalStore(sandbox: temp.sandbox, clock: { clock.now() })
        let shotReviews = ShotReviewAttemptsStore(sandbox: temp.sandbox)
        let customCurves = try CustomCurveStore(sandbox: temp.sandbox)
        let curveSequences = try CurveSequenceStore(sandbox: temp.sandbox)
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        let eventLog = OpenEventLog(sandbox: temp.sandbox, clock: { clock.now() })
        let proposalInbox = OpenMcpProposalInbox(sandbox: temp.sandbox, clock: { clock.now() })
        let auditLog = OpenMcpAuditLog(sandbox: temp.sandbox, clock: { clock.now() })

        let registry = OpenMcpToolRegistry(
            bridge: bridge,
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            factoryCatalog: factoryCatalog,
            eventLog: eventLog,
            proposalInbox: proposalInbox,
            auditLog: auditLog,
            defaultBeanPreference: defaultBeanPreference,
            clock: { clock.now() }
        )

        return OpenMcpAdvFixture(
            temp: temp,
            clock: clock,
            bridge: bridge,
            beanInventory: beanInventory,
            beanMetadata: beanMetadata,
            beanPreparation: beanPreparation,
            defaultBeanPreference: defaultBeanPreference,
            shotHistory: shotHistory,
            brewJournal: brewJournal,
            shotReviews: shotReviews,
            customCurves: customCurves,
            curveSequences: curveSequences,
            factoryCatalog: factoryCatalog,
            eventLog: eventLog,
            proposalInbox: proposalInbox,
            auditLog: auditLog,
            registry: registry
        )
    }

    func cleanup() {
        temp.cleanup()
    }

    func call(
        _ name: String,
        args: [String: Any] = [:]
    ) async throws -> (result: McpToolResult, json: [String: Any]) {
        let res = try await registry.callTool(
            name: name,
            arguments: OpenMcpJSONValue.fromFoundation(args),
            context: fullContext
        )
        let parsed = try JSONSerialization.jsonObject(with: Data(res.contentText.utf8), options: [])
        let dict = try #require(parsed as? [String: Any])
        return (res, dict)
    }
}

// MARK: - Wave 4B Open MCP Advanced Curves Test Suite

@Suite("v0.10.0 Wave 4B: Open MCP PR #386 P0 Advanced Curves Sync")
struct OpenMcpAdvancedCurvesTests {
    // MARK: - Document Builders

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    private func curveObjectWithoutId(_ doc: CustomCurveDocument) throws -> [String: Any] {
        var obj = try parseJSON(try doc.encode())
        obj.removeValue(forKey: "id")
        return obj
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
            let stageName = "浅烘花香二十段压测阶段名称第\(idx + 1)段控压变流参数"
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
            name: "二十段中英混合高级曲线",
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

    // MARK: - 1. list_curves: Ordering, Full 1-20 Stage Schema 4 Summary & Bloom Zero Fake Targets

    @Test("listCurvesOrdersCustomThenAdvancedPresetsThenFactoryAndProjectsFullSchema4WithoutBloomTargets")
    func listCurvesOrdersCustomThenAdvancedPresetsThenFactoryAndProjectsFullSchema4WithoutBloomTargets() async throws {
        let fx = try await OpenMcpAdvFixture.make(prefix: "mcp-adv-list")
        defer { fx.cleanup() }

        let sixStage = try makeSixStageMixedAdvancedDoc()
        try await fx.customCurves.save(sixStage)

        let (res, root) = try await fx.call("list_curves", args: ["query": "", "limit": 10])
        #expect(!res.isError)
        #expect(root["status"] as? String == "available")
        #expect(root["dataOnly"] as? Bool == true)

        let items = try #require(root["items"] as? [[String: Any]])
        // 1 custom + 4 built-in advanced presets + first 5 factory (or truncated by 16_000 char budget, >= 6 items)
        #expect(items.count >= 6)
        #expect(items[0]["id"] as? String == sixStage.id)
        #expect(items[0]["origin"] as? String == "local")
        #expect(items[1]["id"] as? String == AdvancedCurveCatalog.idClassic9To6)
        #expect(items[1]["origin"] as? String == "advanced_preset")
        #expect(items[2]["id"] as? String == AdvancedCurveCatalog.idFlowAdaptive)
        #expect(items[2]["origin"] as? String == "advanced_preset")
        #expect(items[3]["id"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(items[3]["origin"] as? String == "advanced_preset")
        #expect(items[4]["id"] as? String == AdvancedCurveCatalog.idTurbo)
        #expect(items[4]["origin"] as? String == "advanced_preset")
        #expect(items[5]["origin"] as? String == "factory")

        // Verify full 6-stage Schema 4 summary on custom curve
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

        // Stage 1: flow + water
        #expect((stages[0]["index"] as? NSNumber)?.intValue == 1)
        #expect(stages[0]["action"] as? String == "flow")
        #expect((stages[0]["targetMlPerSecond"] as? NSNumber)?.doubleValue == 3.0)
        #expect(stages[0]["targetBar"] == nil)
        #expect(stages[0]["exitType"] as? String == "water")
        #expect((stages[0]["exitWaterMl"] as? NSNumber)?.doubleValue == 18.0)

        // Stage 2: bloom — MUST NEVER emit targetBar or targetMlPerSecond
        #expect((stages[1]["index"] as? NSNumber)?.intValue == 2)
        #expect(stages[1]["action"] as? String == "bloom")
        #expect(stages[1]["targetBar"] == nil)
        #expect(stages[1]["targetMlPerSecond"] == nil)
        #expect(stages[1]["exitType"] as? String == "time")
        #expect((stages[1]["exitTimeSeconds"] as? NSNumber)?.intValue == 18)
        #expect((stages[1]["safetyTimeoutSeconds"] as? NSNumber)?.intValue == 30)

        // Stage 4: pressure_follow + weight + explicit safety overrides
        #expect(stages[3]["action"] as? String == "pressure_follow")
        #expect((stages[3]["targetBar"] as? NSNumber)?.doubleValue == 8.5)
        #expect(stages[3]["targetMlPerSecond"] == nil)
        #expect((stages[3]["exitWeightGrams"] as? NSNumber)?.doubleValue == 22.0)
        #expect((stages[3]["safetyTimeoutSeconds"] as? NSNumber)?.intValue == 45)
        #expect((stages[3]["safetyWaterMl"] as? NSNumber)?.intValue == 90)

        // Verify built-in adv-preset-blooming also omits targetBar & targetMlPerSecond on its bloom stage
        let bloomingRecipe = try #require(items[3]["recipe"] as? [String: Any])
        let bloomingStages = try #require(bloomingRecipe["stages"] as? [[String: Any]])
        #expect(bloomingStages.count == 4)
        #expect(bloomingStages[1]["action"] as? String == "bloom")
        #expect(bloomingStages[1]["targetBar"] == nil)
        #expect(bloomingStages[1]["targetMlPerSecond"] == nil)

        // Query search finds built-in advanced preset by ID
        let (searchRes, searchRoot) = try await fx.call("list_curves", args: ["query": "adv-preset-turbo", "limit": 10])
        #expect(!searchRes.isError)
        let searchItems = try #require(searchRoot["items"] as? [[String: Any]])
        #expect(searchItems.count == 1)
        #expect(searchItems[0]["id"] as? String == AdvancedCurveCatalog.idTurbo)
        #expect(searchItems[0]["origin"] as? String == "advanced_preset")
    }

    // MARK: - 2. get_curve_document: Schema 4 draft-* (up to 20-stage CJK / 32 KiB) & adv-preset-*

    @Test("getCurveDocumentSupportsSchema4Draft20StageCjkAndAdvPresetReadOnlyCopyTemplate")
    func getCurveDocumentSupportsSchema4Draft20StageCjkAndAdvPresetReadOnlyCopyTemplate() async throws {
        let fx = try await OpenMcpAdvFixture.make(prefix: "mcp-adv-doc")
        defer { fx.cleanup() }

        let advDoc = try makeSixStageMixedAdvancedDoc()
        let legacyDoc = try makeLegacySchema3Doc()
        try await fx.customCurves.save(advDoc)
        try await fx.customCurves.save(legacyDoc)

        // 1. Schema 4 draft-* includes isAdvanced: true
        let (advRes, advRoot) = try await fx.call("get_curve_document", args: ["id": advDoc.id])
        #expect(!advRes.isError)
        #expect(advRoot["status"] as? String == "available")
        #expect(advRoot["origin"] as? String == "local")
        #expect(advRoot["isAdvanced"] as? Bool == true)
        #expect(advRoot["dataOnly"] as? Bool == true)
        let rawAdv = try #require(advRoot["document"] as? [String: Any])
        #expect((rawAdv["schema"] as? NSNumber)?.intValue == 4)
        #expect(rawAdv["advancedProfile"] != nil)

        // 2. Legacy Schema 3 draft-* stays backward compatible (no isAdvanced flag)
        let (legRes, legRoot) = try await fx.call("get_curve_document", args: ["id": legacyDoc.id])
        #expect(!legRes.isError)
        #expect(legRoot["status"] as? String == "available")
        #expect(legRoot["origin"] as? String == "local")
        #expect(legRoot["isAdvanced"] == nil)

        // 3. Built-in adv-preset-blooming returns origin="advanced_preset", readOnly=true, isAdvanced=true, copyTemplate without id
        let (presetRes, presetRoot) = try await fx.call("get_curve_document", args: ["id": AdvancedCurveCatalog.idBlooming])
        #expect(!presetRes.isError)
        #expect(presetRoot["status"] as? String == "available")
        #expect(presetRoot["origin"] as? String == "advanced_preset")
        #expect(presetRoot["readOnly"] as? Bool == true)
        #expect(presetRoot["isAdvanced"] as? Bool == true)
        #expect(presetRoot["sourceId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(presetRoot["dataOnly"] as? Bool == true)
        let expectedSpec = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming))
        let expectedPresetDoc = try AdvancedCurveCatalog.toDocument(expectedSpec)
        #expect(presetRoot["sourceFingerprint"] as? String == (try CustomCurveFingerprint.of(expectedPresetDoc)))
        let copyTemplate = try #require(presetRoot["copyTemplate"] as? [String: Any])
        #expect(copyTemplate["id"] == nil)
        #expect((copyTemplate["schema"] as? NSNumber)?.intValue == 4)
        #expect(copyTemplate["advancedProfile"] != nil)

        // 4. Unknown valid-format adv-preset-* -> unavailable; malformed ID -> error
        let (missingRes, missingRoot) = try await fx.call("get_curve_document", args: ["id": "adv-preset-not-found"])
        #expect(!missingRes.isError)
        #expect(missingRoot["status"] as? String == "unavailable")

        let (badRes, badRoot) = try await fx.call("get_curve_document", args: ["id": "adv-preset-BAD_ID"])
        #expect(badRes.isError)
        #expect(badRoot["status"] as? String == "invalid_arguments")

        // 5. 20-stage CJK Schema 4 curve fits widened 32 KiB limit across save -> get_curve_document -> list_curves
        let doc20 = try makeTwentyStageCjkAdvancedDoc()
        let encodedBytes = try doc20.encode().utf8.count
        #expect(encodedBytes > 3_500 && encodedBytes <= DomainReadOnlyQuery.maxCurveDocumentBytes)

        let (save20Res, save20Root) = try await fx.call("save_custom_curve", args: [
            "operation": "create",
            "curve": try curveObjectWithoutId(doc20),
        ])
        #expect(!save20Res.isError)
        #expect(save20Root["status"] as? String == "saved")
        let saved20Id = try #require(save20Root["curveId"] as? String)

        let (doc20Res, doc20Root) = try await fx.call("get_curve_document", args: ["id": saved20Id])
        #expect(!doc20Res.isError)
        #expect(doc20Root["status"] as? String == "available")
        #expect(doc20Root["isAdvanced"] as? Bool == true)

        let (list20Res, list20Root) = try await fx.call("list_curves", args: ["query": "二十段", "limit": 10])
        #expect(!list20Res.isError)
        let list20Items = try #require(list20Root["items"] as? [[String: Any]])
        #expect(list20Items.count == 1)
        let list20Recipe = try #require(list20Items[0]["recipe"] as? [String: Any])
        #expect((list20Recipe["stages"] as? [[String: Any]])?.count == 20)
    }

    // MARK: - 3. get_machine_context, list_beans, get_bean_detail, list_extraction_history & get_extraction_samples

    @Test("machineContextBeansAndHistoryResolveAdvPresetNamesSlotKindsAndPhysics")
    func machineContextBeansAndHistoryResolveAdvPresetNamesSlotKindsAndPhysics() async throws {
        // Deliberately pass stale kind="factory" & missing/raw-ID names from bridge to confirm OpenMcpToolRegistry upgrades them!
        let fx = try await OpenMcpAdvFixture.make(
            prefix: "mcp-adv-ctx",
            presetSlots: [
                DomainReadOnlyQuery.PresetSlotSummary(
                    slot: 1,
                    label: "A",
                    curveId: AdvancedCurveCatalog.idBlooming,
                    name: nil,
                    kind: "factory"
                ),
                DomainReadOnlyQuery.PresetSlotSummary(
                    slot: 2,
                    label: "B",
                    curveId: AdvancedCurveCatalog.idTurbo,
                    name: AdvancedCurveCatalog.idTurbo,
                    kind: "factory"
                ),
                DomainReadOnlyQuery.PresetSlotSummary(
                    slot: 3,
                    label: "C",
                    curveId: "factory-v3-001",
                    name: nil,
                    kind: "factory"
                ),
            ]
        )
        defer { fx.cleanup() }

        // 1. get_machine_context resolves adv-preset-* slot kind="advanced_preset" & display names
        let (ctxRes, ctxRoot) = try await fx.call("get_machine_context")
        #expect(!ctxRes.isError)
        let slots = try #require(ctxRoot["presetSlots"] as? [[String: Any]])
        let slotA = try #require(slots.first(where: { ($0["slot"] as? NSNumber)?.intValue == 1 }))
        #expect(slotA["curveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(slotA["kind"] as? String == "advanced_preset")
        #expect(slotA["name"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)

        let slotB = try #require(slots.first(where: { ($0["slot"] as? NSNumber)?.intValue == 2 }))
        #expect(slotB["curveId"] as? String == AdvancedCurveCatalog.idTurbo)
        #expect(slotB["kind"] as? String == "advanced_preset")
        #expect(slotB["name"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idTurbo)?.nameZh)

        let slotC = try #require(slots.first(where: { ($0["slot"] as? NSNumber)?.intValue == 3 }))
        #expect(slotC["kind"] as? String == "factory")
        #expect((slotC["name"] as? String)?.isEmpty == false)

        // 2. upsert_bean_batch accepts adv-preset-* as defaultCurveId & list_beans/get_bean_detail resolve defaultCurveName
        let (upsertRes, upsertRoot) = try await fx.call("upsert_bean_batch", args: [
            "operation": "create_bean_batch",
            "beanName": "埃塞水洗花魁",
            "initialGrams": 250.0,
            "defaultCurveId": AdvancedCurveCatalog.idBlooming,
        ])
        #expect(!upsertRes.isError)
        #expect(upsertRoot["status"] as? String == "saved")
        #expect(upsertRoot["defaultCurveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(upsertRoot["defaultCurveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)
        let createdBatchId = try #require(upsertRoot["batchId"] as? String)
        let createdBeanId = try #require(upsertRoot["beanId"] as? String)
        #expect(await fx.beanMetadata.defaultCurveIdOf(createdBeanId) == AdvancedCurveCatalog.idBlooming)

        let (beansRes, beansRoot) = try await fx.call("list_beans", args: ["query": "花魁"])
        #expect(!beansRes.isError)
        let beanItems = try #require(beansRoot["items"] as? [[String: Any]])
        #expect(beanItems.count == 1)
        #expect(beanItems[0]["defaultCurveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(beanItems[0]["defaultCurveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)

        let (detailRes, detailRoot) = try await fx.call("get_bean_detail", args: ["batchId": createdBatchId])
        #expect(!detailRes.isError)
        let beanObj = try #require(detailRoot["bean"] as? [String: Any])
        #expect(beanObj["defaultCurveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(beanObj["defaultCurveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)

        // Edit bean batch to switch defaultCurveId to another adv-preset-*
        let (editRes, editRoot) = try await fx.call("upsert_bean_batch", args: [
            "operation": "edit_bean_batch",
            "batchId": createdBatchId,
            "defaultCurveId": AdvancedCurveCatalog.idClassic9To6,
        ])
        #expect(!editRes.isError)
        #expect(editRoot["defaultCurveId"] as? String == AdvancedCurveCatalog.idClassic9To6)
        #expect(editRoot["defaultCurveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idClassic9To6)?.nameZh)

        // propose_bean_entry also accepts adv-preset-* without mutating BeanInventoryStore
        let batchesBefore = await fx.beanInventory.batches().count
        let (propBeanRes, propBeanRoot) = try await fx.call("propose_bean_entry", args: [
            "operation": "create_bean_batch",
            "beanName": "哥伦比亚瑰夏",
            "initialGrams": 200.0,
            "defaultCurveId": AdvancedCurveCatalog.idTurbo,
        ])
        #expect(!propBeanRes.isError)
        #expect(propBeanRoot["saved"] as? Bool == false)
        #expect(propBeanRoot["defaultCurveId"] as? String == AdvancedCurveCatalog.idTurbo)
        #expect(propBeanRoot["defaultCurveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idTurbo)?.nameZh)
        #expect(await fx.beanInventory.batches().count == batchesBefore)

        // Unknown adv-preset-* is rejected by upsert_bean_batch
        let (badBeanRes, badBeanRoot) = try await fx.call("upsert_bean_batch", args: [
            "operation": "create_bean_batch",
            "beanName": "Bad Preset Bean",
            "initialGrams": 150.0,
            "defaultCurveId": "adv-preset-does-not-exist",
        ])
        #expect(badBeanRes.isError)
        #expect(badBeanRoot["status"] as? String == "invalid_arguments")

        // 3. list_extraction_history & get_extraction_samples resolve adv-preset-* name + STAGE_COMPLETE + physicsDiagnostics
        let nowMs = fx.clock.now()
        let shotId = try await fx.shotHistory.begin(curveId: AdvancedCurveCatalog.idBlooming, atMs: nowMs - 40_000, slot: 7)
        let samples: [ShotPoint] = (0..<24).map { i in
            let bev = i >= 6 ? (i - 5) * 190 : 0
            return ShotPoint(
                elapsedMs: Int64(i) * 500,
                pressureTenthsBar: i < 4 ? 25 : 80,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: i * 30,
                temperatureHundredthsC: 9400,
                weightHundredthsGram: bev,
                brewing: true,
                beverageHundredthsGram: bev,
                beverageSource: .confirmed,
                beverageSegmentId: 0
            )
        }
        try await fx.shotHistory.saveSamples(id: shotId, points: samples)
        try await fx.shotHistory.transition(
            status: .ended,
            reason: "STAGE_COMPLETE",
            weightHundredthsGram: 4500,
            atMs: nowMs - 2_000,
            timing: ShotTimingEvidence(shotId: shotId, seconds: 38, sampleCoverageMs: 38_000, interrupted: false)
        )

        let (histRes, histRoot) = try await fx.call("list_extraction_history", args: ["limit": 10])
        #expect(!histRes.isError)
        let histItems = try #require(histRoot["items"] as? [[String: Any]])
        let shotItem = try #require(histItems.first(where: { ($0["shotId"] as? String) == shotId }))
        #expect(shotItem["curveId"] as? String == AdvancedCurveCatalog.idBlooming)
        #expect(shotItem["curveName"] as? String == AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)?.nameZh)
        #expect(shotItem["stopReason"] as? String == "STAGE_COMPLETE")
        let histPhys = try #require(shotItem[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])
        let histTransitions = try #require(histPhys["estimatedStageTransitions"] as? [[String: Any]])
        #expect(!histTransitions.isEmpty)

        let (sampleRes, sampleRoot) = try await fx.call("get_extraction_samples", args: ["shotId": shotId])
        #expect(!sampleRes.isError)
        let samplePhys = try #require(sampleRoot[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])
        let sampleTransitions = try #require(samplePhys["estimatedStageTransitions"] as? [[String: Any]])
        #expect(sampleTransitions.count == histTransitions.count)
    }

    // MARK: - 4. save_custom_curve & propose_custom_curve: Anti-Degradation, Flow-First Schema 4 & Inbox Summary

    @Test("saveAndProposeCustomCurveEnforceAntiDegradationPermitFlowFirstSchema4AndWriteAdvancedInboxSummary")
    func saveAndProposeCustomCurveEnforceAntiDegradationPermitFlowFirstSchema4AndWriteAdvancedInboxSummary() async throws {
        let fx = try await OpenMcpAdvFixture.make(prefix: "mcp-adv-write")
        defer { fx.cleanup() }

        let existingAdv = try makeSixStageMixedAdvancedDoc()
        try await fx.customCurves.save(existingAdv)

        // A. Legacy Schema 1 overwrite -> rejected in BOTH save_custom_curve and propose_custom_curve with "schema 4" message
        let legacySchema1Obj: [String: Any] = [
            "schema": 1,
            "kind": "openhoyi.local-curve",
            "name": "Downgraded Legacy S1",
            "temperatureC": 93,
            "targetHundredthsGram": 3600,
            "controlMode": "pressure",
            "stages": [
                ["target": 30, "waterTenthsMl": 150],
                ["target": 90, "waterTenthsMl": 350],
            ],
        ]
        let (saveBad1Res, saveBad1Root) = try await fx.call("save_custom_curve", args: [
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": legacySchema1Obj,
        ])
        #expect(saveBad1Res.isError)
        #expect(saveBad1Root["status"] as? String == "invalid_arguments")
        let saveBad1Msg = try #require(saveBad1Root["message"] as? String)
        #expect(saveBad1Msg.lowercased().contains("schema 4"))

        let (propBad1Res, propBad1Root) = try await fx.call("propose_custom_curve", args: [
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": legacySchema1Obj,
        ])
        #expect(propBad1Res.isError)
        #expect(propBad1Root["status"] as? String == "invalid_arguments")
        let propBad1Msg = try #require(propBad1Root["message"] as? String)
        #expect(propBad1Msg.lowercased().contains("schema 4"))

        // B. Legacy Schema 3 overwrite -> also rejected with "schema 4" message
        let legacy3 = try makeLegacySchema3Doc(id: existingAdv.id, name: "Downgraded Legacy S3")
        let (saveBad3Res, saveBad3Root) = try await fx.call("save_custom_curve", args: [
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": try curveObjectWithoutId(legacy3),
        ])
        #expect(saveBad3Res.isError)
        #expect((saveBad3Root["message"] as? String)?.lowercased().contains("schema 4") == true)

        // Confirm stored Schema 4 curve was NOT modified or overwritten, and inbox stayed empty
        #expect(await fx.customCurves.find(id: existingAdv.id) == existingAdv)
        #expect(await fx.proposalInbox.pendingEntries().isEmpty)

        // C. Valid Schema 4 replace whose Stage 0 is `.flow` and Stage 1 is `.bloom` -> succeeds in propose & save!
        let flowFirstProfile = AdvancedCurveProfile(
            stages: [
                .init(name: "定流润粉", action: .flow, targetTenths: 28, exitType: .water, exitValue: 200),
                .init(name: "停泵闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 16),
                .init(name: "恒流主萃", action: .flow, targetTenths: 20, exitType: .weight, exitValue: 4200),
            ],
            compensationHundredthsGram: 0
        )
        let flowFirstAdv = CustomCurveDocument(
            id: existingAdv.id,
            name: "定流首段高级替换",
            temperatureC: 94,
            targetHundredthsGram: flowFirstProfile.finalTargetWeightHundredthsGram,
            controlMode: .flow,
            stages: flowFirstProfile.legacySummaryStages(),
            totalWaterLimitMl: flowFirstProfile.totalSafetyWaterBudgetMl,
            category: "浅烘",
            advancedProfile: flowFirstProfile
        )
        try flowFirstAdv.validate()

        // Propose -> inbox summary MUST be "<temp>°C · advanced · <N> stages"
        let (propOkRes, propOkRoot) = try await fx.call("propose_custom_curve", args: [
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": try curveObjectWithoutId(flowFirstAdv),
        ])
        #expect(!propOkRes.isError)
        #expect(propOkRoot["saved"] as? Bool == false)
        let proposalId = try #require(propOkRoot["proposalId"] as? String)
        let inboxEntry = try #require(await fx.proposalInbox.find(proposalId: proposalId))
        #expect(inboxEntry.summary == "94°C · advanced · 3 stages")
        let decodedProposal = try #require(try inboxEntry.decodeCurveProposal())
        #expect(decodedProposal.inboxSummary() == "94°C · advanced · 3 stages")
        #expect(decodedProposal.after.isAdvancedMode == true)
        #expect(decodedProposal.after.advancedProfile?.stages.count == 3)
        // Store still has original 6-stage curve because propose never saves silently
        #expect(await fx.customCurves.find(id: existingAdv.id)?.advancedProfile?.stages.count == 6)

        // Direct save_custom_curve -> commits valid flow-first Schema 4 replacement
        let (saveOkRes, saveOkRoot) = try await fx.call("save_custom_curve", args: [
            "operation": "replace",
            "targetId": existingAdv.id,
            "curve": try curveObjectWithoutId(flowFirstAdv),
        ])
        #expect(!saveOkRes.isError)
        #expect(saveOkRoot["status"] as? String == "saved")
        let persisted = try #require(await fx.customCurves.find(id: existingAdv.id))
        #expect(persisted.isAdvancedMode == true)
        #expect(persisted.advancedProfile?.stages.count == 3)
        #expect(persisted.advancedProfile?.stages.first?.action == .flow)

        // Replacing a built-in adv-preset-* directly is rejected
        let (replacePresetRes, _) = try await fx.call("save_custom_curve", args: [
            "operation": "replace",
            "targetId": AdvancedCurveCatalog.idBlooming,
            "curve": try curveObjectWithoutId(flowFirstAdv),
        ])
        #expect(replacePresetRes.isError)
    }

    // MARK: - 5. copy_from_factory from adv-preset-* & OpenMcpProposalInbox Stale Fingerprint Validation

    @Test("copyFromFactoryFromAdvPresetWorksInProposeAndSaveAndInboxStaleCheckNeverFalselyExpires")
    func copyFromFactoryFromAdvPresetWorksInProposeAndSaveAndInboxStaleCheckNeverFalselyExpires() async throws {
        let fx = try await OpenMcpAdvFixture.make(prefix: "mcp-adv-copy")
        defer { fx.cleanup() }

        // 1. Read adv-preset-blooming copyTemplate via get_curve_document
        let (presetRes, presetRoot) = try await fx.call("get_curve_document", args: ["id": AdvancedCurveCatalog.idBlooming])
        #expect(!presetRes.isError)
        let sourceFingerprint = try #require(presetRoot["sourceFingerprint"] as? String)
        var copyTemplate = try #require(presetRoot["copyTemplate"] as? [String: Any])
        copyTemplate["name"] = "我的长闷蒸改版"
        copyTemplate["temperatureC"] = 95

        // 2. propose_custom_curve with copy_from_factory from adv-preset-blooming
        let (propCopyRes, propCopyRoot) = try await fx.call("propose_custom_curve", args: [
            "operation": "copy_from_factory",
            "sourceId": AdvancedCurveCatalog.idBlooming,
            "curve": copyTemplate,
        ])
        #expect(!propCopyRes.isError)
        #expect(propCopyRoot["saved"] as? Bool == false)
        let proposalId = try #require(propCopyRoot["proposalId"] as? String)

        let entry = try #require(await fx.proposalInbox.find(proposalId: proposalId))
        #expect(entry.summary == "95°C · advanced · 4 stages")
        let decoded = try #require(try entry.decodeCurveProposal())
        #expect(decoded.operation == .copyFromFactory)
        #expect(decoded.factorySourceId == AdvancedCurveCatalog.idBlooming)
        #expect(decoded.factorySourceTag == "advanced-preset")
        #expect(decoded.factorySourceFingerprint == sourceFingerprint)

        // 3. OpenMcpProposalInbox.expireStaleProposals MUST keep unchanged adv-preset-* proposal `.pending` (never falsely stale!)
        let catalog = fx.factoryCatalog
        let expiredWhenFresh = await fx.proposalInbox.expireStaleProposals(
            customCurveStore: fx.customCurves,
            curveSequenceStore: fx.curveSequences,
            beanInventoryStore: fx.beanInventory,
            beanMetadataStore: fx.beanMetadata,
            brewJournalStore: fx.brewJournal,
            resolveFactory: { id in catalog.curve(id: id) }
        )
        #expect(expiredWhenFresh.isEmpty)
        #expect(await fx.proposalInbox.find(proposalId: proposalId)?.status == .pending)

        // Also confirm DomainEditorDraftTokens.putCurve accepts the decoded inbox proposal without `.staleRevision`
        let draftTokens = DomainEditorDraftTokens()
        let draftToken = try await draftTokens.putCurve(
            proposal: decoded,
            store: fx.customCurves,
            resolveFactory: { id in catalog.curve(id: id) }
        )
        #expect(await draftTokens.isCurveAvailable(token: draftToken) == true)

        // 4. When the underlying adv-preset-* fingerprint drifts, expireStaleProposals MUST mark it `.expired`
        let mutatedSpec = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming))
        var mutatedProfile = mutatedSpec.profile
        mutatedProfile.compensationHundredthsGram = 50
        let mutatedPresetDoc = CustomCurveDocument(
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
        let expiredOnDrift = await fx.proposalInbox.expireStaleProposals(
            customCurveStore: fx.customCurves,
            curveSequenceStore: fx.curveSequences,
            beanInventoryStore: fx.beanInventory,
            beanMetadataStore: fx.beanMetadata,
            brewJournalStore: fx.brewJournal,
            resolveFactory: { id in catalog.curve(id: id) },
            resolveAdvancedPreset: { id in id == mutatedPresetDoc.id ? mutatedPresetDoc : nil }
        )
        #expect(expiredOnDrift.count == 1)
        #expect(expiredOnDrift.first?.proposalId == proposalId)

        let (statusRes, statusRoot) = try await fx.call("get_proposal_status", args: ["proposalId": proposalId])
        #expect(!statusRes.isError)
        #expect(statusRoot["status"] as? String == "expired")

        // 5. Direct save_custom_curve with copy_from_factory from adv-preset-blooming saves a new draft-* Schema 4 curve
        copyTemplate["name"] = "直存长闷蒸副本"
        let (saveCopyRes, saveCopyRoot) = try await fx.call("save_custom_curve", args: [
            "operation": "copy_from_factory",
            "sourceId": AdvancedCurveCatalog.idBlooming,
            "curve": copyTemplate,
        ])
        #expect(!saveCopyRes.isError)
        #expect(saveCopyRoot["status"] as? String == "saved")
        let copiedId = try #require(saveCopyRoot["curveId"] as? String)
        #expect(DomainProposalTextPolicy.isValidDraftCurveId(copiedId))
        let savedCopy = try #require(await fx.customCurves.find(id: copiedId))
        #expect(savedCopy.isAdvancedMode == true)
        #expect(savedCopy.temperatureC == 95)
        #expect(savedCopy.name == "直存长闷蒸副本")
    }

    // MARK: - 6. Sequences Reject Advanced Curves, 28-Tool Contract & Shared DomainBridge Parity

    @Test("sequencesRejectAdvancedCurvesAndDescriptorsAndSharedDomainValidatorsUpholdParity")
    func sequencesRejectAdvancedCurvesAndDescriptorsAndSharedDomainValidatorsUpholdParity() async throws {
        let fx = try await OpenMcpAdvFixture.make(prefix: "mcp-adv-seq")
        defer { fx.cleanup() }

        let advDoc = try makeSixStageMixedAdvancedDoc()
        let legacyDoc = try makeLegacySchema3Doc()
        try await fx.customCurves.save(advDoc)
        try await fx.customCurves.save(legacyDoc)

        // 1. Both propose_curve_sequence and save_curve_sequence reject adv-preset-* sourceCurveId
        let seqWithAdvPresetArgs: [String: Any] = [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Bad Adv Preset Sequence",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": AdvancedCurveCatalog.idTurbo,
                        "stepName": "Adv Preset Step",
                        "curve": try parseJSON(try legacyDoc.encode()),
                        "repeatCount": 1,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ] as [String: Any],
        ]
        let (propSeqPresetRes, _) = try await fx.call("propose_curve_sequence", args: seqWithAdvPresetArgs)
        #expect(propSeqPresetRes.isError)
        let (saveSeqPresetRes, _) = try await fx.call("save_curve_sequence", args: seqWithAdvPresetArgs)
        #expect(saveSeqPresetRes.isError)

        // 2. Both propose_curve_sequence and save_curve_sequence reject embedded Schema 4 advanced curve
        let seqWithSchema4Args: [String: Any] = [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Bad Schema 4 Sequence",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": advDoc.id,
                        "stepName": "Schema 4 Step",
                        "curve": try parseJSON(try advDoc.encode()),
                        "repeatCount": 1,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ] as [String: Any],
        ]
        let (propSeqS4Res, _) = try await fx.call("propose_curve_sequence", args: seqWithSchema4Args)
        #expect(propSeqS4Res.isError)
        let (saveSeqS4Res, _) = try await fx.call("save_curve_sequence", args: seqWithSchema4Args)
        #expect(saveSeqS4Res.isError)
        #expect(await fx.proposalInbox.pendingEntries().isEmpty)
        #expect(await fx.curveSequences.list().isEmpty)

        // 3. Preserve exact Open MCP 13 read / 28 total tool contract with synced Schema 4 & adv-preset-* descriptions
        let readTools = await fx.registry.listTools(for: [.read])
        let allTools = await fx.registry.listTools(for: Set(OpenMcpScope.allCases))
        #expect(readTools.count == 13)
        #expect(allTools.count == 28)

        let byName = Dictionary(uniqueKeysWithValues: allTools.map { ($0.name, $0) })
        #expect(byName["list_curves"]?.description.contains("adv-preset-*") == true)
        #expect(byName["get_curve_document"]?.description.contains("adv-preset-*") == true)
        #expect(byName["get_machine_context"]?.description.contains("advanced_preset") == true)
        #expect(byName["propose_custom_curve"]?.description.contains("schema 4") == true)
        #expect(byName["propose_custom_curve"]?.description.contains("adv-preset-*") == true)
        #expect(byName["save_custom_curve"]?.description.contains("schema 4") == true)
        #expect(byName["save_custom_curve"]?.description.contains("adv-preset-*") == true)
        #expect(byName["propose_curve_sequence"]?.description.contains("adv-preset-*") == true)
        #expect(byName["save_curve_sequence"]?.description.contains("adv-preset-*") == true)
        #expect(byName["upsert_bean_batch"]?.description.contains("adv-preset-*") == true)

        // 4. Shared DomainActionProposalValidator parity (preset slot accepts adv-preset-*, curve meta preserves advancedProfile, delete rejects adv-preset-*)
        let slotProposal = try DomainActionProposalValidator.validatePresetSlot(
            argumentsJSON: #"{"slot":"A","curveId":"\#(AdvancedCurveCatalog.idClassic9To6)"}"#,
            resolveBindableCurve: { id in AdvancedCurveCatalog.template(for: id)?.nameZh },
            currentPresetSlotCurveId: { _ in nil }
        )
        #expect(slotProposal.afterCurveId == AdvancedCurveCatalog.idClassic9To6)

        let metaProposal = try DomainActionProposalValidator.validateCurveMeta(
            argumentsJSON: #"{"curveId":"\#(advDoc.id)","name":"水洗花香六段改名","category":"中烘"}"#,
            findCustomCurve: { id in id == advDoc.id ? advDoc : nil }
        )
        let renamedDoc = try metaProposal.updatedDocument()
        #expect(renamedDoc.name == "水洗花香六段改名")
        #expect(renamedDoc.category == "中烘")
        #expect(renamedDoc.isAdvancedMode == true)
        #expect(renamedDoc.advancedProfile == advDoc.advancedProfile)

        #expect(throws: DomainProposalValidationError.invalidArguments("Built-in advanced preset curves cannot be deleted")) {
            _ = try DomainActionProposalValidator.validateCurveDelete(
                argumentsJSON: #"{"id":"\#(AdvancedCurveCatalog.idTurbo)"}"#,
                findCustomCurve: { _ in nil },
                findUserSequence: { _ in nil },
                affectedPresetSlots: { _ in [] }
            )
        }
    }
}
