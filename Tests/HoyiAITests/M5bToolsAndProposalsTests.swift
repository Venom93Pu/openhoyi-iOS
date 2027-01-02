import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("M5b Task 5: Capability-Gated 15/16 Zero-Write Tools & 4 Anti-ABA Draft Proposals over DomainBridge")
struct M5bToolsAndProposalsTests {
    // MARK: - Local Read-Only Test Fixture (Zero BLE; Bridges Real HoyiData Stores via DomainBridge)

    private actor FixtureDataSource: AiReadOnlyDataSource {
        let curveStore: CustomCurveStore
        let sequenceStore: CurveSequenceStore
        let inventory: BeanInventoryStore
        let metadata: BeanMetadataStore
        let journal: BrewJournalStore
        let shotStore: ShotHistoryStore
        let factoryCatalog: BundledFactoryCurveCatalog
        let library: CurveLibrary
        let draftTokens: DomainEditorDraftTokens

        private var overrideCurveSummaries: [DomainReadOnlyQuery.CurveSummary]?

        init(
            sandbox: StorageSandbox,
            draftTokens: DomainEditorDraftTokens
        ) throws {
            self.curveStore = try CustomCurveStore(sandbox: sandbox)
            self.sequenceStore = try CurveSequenceStore(sandbox: sandbox)
            self.inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
            self.metadata = try BeanMetadataStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
            self.journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
            self.shotStore = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_740_000_000_000 })
            self.factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
            self.library = CurveLibrary(
                factoryCatalog: factoryCatalog,
                customCurveStore: curveStore,
                sequenceStore: sequenceStore
            )
            self.draftTokens = draftTokens
        }

        func setOverrideCurveSummaries(_ summaries: [DomainReadOnlyQuery.CurveSummary]?) {
            overrideCurveSummaries = summaries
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
            if let overrideCurveSummaries {
                return overrideCurveSummaries
            }
            let customDocs = await curveStore.list()
            let customRows = customDocs.map(DomainReadOnlyQuery.fromDocument)
            let factoryRows = factoryCatalog.curves.prefix(5).map(DomainReadOnlyQuery.fromFactory)
            return customRows + factoryRows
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
            let curveItems = await library.items()
            let curveNames = Dictionary(uniqueKeysWithValues: curveItems.map { ($0.id, $0.name) })
            return AiBeansReadOnlySnapshot(
                batches: batches,
                beanMetadata: beanMeta,
                batchMetadata: batchMeta,
                preparation: nil,
                todayEpochDay: 20_010,
                metadataAvailable: true,
                preparationAvailable: true,
                curveNames: curveNames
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

        // MARK: - DomainBridge Validation & Draft Token Staging (Zero Direct Writes!)

        func validateCurveProposal(
            argumentsJSON: String,
            availableImageIds: Set<String>
        ) async throws -> DomainCustomCurveProposal {
            let catalog = factoryCatalog
            return try await DomainCurveProposalValidator.validate(
                argumentsJSON: argumentsJSON,
                store: curveStore,
                resolveFactory: { id in catalog.curve(id: id) },
                availableImageIds: availableImageIds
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
                onCommitted: onCommitted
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

        func stageBeanDraftToken(
            proposal: DomainBeanProposal,
            originCurrent: @escaping @Sendable () async -> Bool,
            onCommitted: @escaping @Sendable () async -> Void
        ) async throws -> String? {
            let inv = inventory
            let meta = metadata
            return try await draftTokens.putBean(
                proposal: proposal,
                beanExists: { id in await inv.batches().contains { $0.batch.bean.id == id } },
                originCurrent: originCurrent,
                currentFlavor: { id in await meta.flavorOf(id) },
                currentEditSnapshot: { batchId in
                    guard let bb = await inv.batch(id: batchId) else { return nil }
                    return DomainBeanEditSnapshot.from(
                        batch: bb.batch,
                        beanMeta: await meta.metadataOf(bb.batch.bean.id),
                        batchMeta: await meta.batchMetadataOf(batchId)
                    )
                },
                onCommitted: onCommitted
            )
        }

        func validateSequenceProposal(argumentsJSON: String) async throws -> DomainSequenceProposal {
            try await DomainActionProposalValidator.validateSequence(
                argumentsJSON: argumentsJSON,
                store: sequenceStore
            )
        }

        func stageSequenceDraftToken(
            proposal: DomainSequenceProposal,
            originCurrent: @escaping @Sendable () async -> Bool,
            onCommitted: @escaping @Sendable () async -> Void
        ) async throws -> String? {
            try await draftTokens.putSequence(
                proposal: proposal,
                store: sequenceStore,
                originCurrent: originCurrent,
                onCommitted: onCommitted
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

        func stageBrewReviewDraftToken(
            proposal: DomainBrewReviewProposal,
            originCurrent: @escaping @Sendable () async -> Bool,
            onCommitted: @escaping @Sendable () async -> Void
        ) async throws -> String? {
            try await draftTokens.putReview(
                proposal: proposal,
                journal: journal,
                originCurrent: originCurrent,
                onCommitted: onCommitted
            )
        }
    }

    private func makeSandbox(prefix: String = "m5b-tools") throws -> (base: URL, sandbox: StorageSandbox) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        return (base, sandbox)
    }

    private func parseJSON(_ raw: String) throws -> [String: Any] {
        let obj = try JSONSerialization.jsonObject(with: Data(raw.utf8), options: [])
        return try #require(obj as? [String: Any])
    }

    private func sampleEditableCurve(
        id: String = "draft-22222222-2222-4222-8222-222222222222",
        name: String = "Balanced Espresso 9bar"
    ) -> CustomCurveDocument {
        CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 300),
            ],
            totalWaterLimitMl: 45,
            configuration: CustomCurveDocument.Configuration(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                    CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                ]
            )
        )
    }

    // MARK: - 1. Capability-Gated 16 vs 15 Tool Declarations & Direct web_search Refusal

    @Test("toolDeclarationsExposeExact16ForDeepSeekAndExact15ForOtherThreeProtocolsAndRefuseDirectWebSearch")
    func toolDeclarationsExposeExact16ForDeepSeekAndExact15ForOtherThreeProtocolsAndRefuseDirectWebSearch() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-decl")
        defer { try? FileManager.default.removeItem(at: base) }

        let deepSeek = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        let openAI = AiProviderProfile(
            id: "oai",
            name: "OpenAI",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-4.1",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        let claude = AiProviderProfile(
            id: "claude",
            name: "Claude",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        let gemini = AiProviderProfile(
            id: "gemini",
            name: "Gemini",
            protocolKind: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com",
            modelId: "gemini-2.5-flash",
            supportsVision: true,
            supportsReasoningEffort: true
        )

        let dsTools = AiToolRegistry.toolDeclarations(for: deepSeek)
        #expect(dsTools.count == 25)
        #expect(dsTools.contains(where: { $0.name == "web_search" }))
        #expect(dsTools.contains(where: { $0.name == "shot_review_dossier" }))

        for nonDS in [openAI, claude, gemini] {
            let decls = AiToolRegistry.toolDeclarations(for: nonDS)
            #expect(decls.count == 24)
            #expect(!decls.contains(where: { $0.name == "web_search" }))
            #expect(decls.contains(where: { $0.name == "shot_review_dossier" }))
            // Verify every JSON schema is valid JSON object and zero direct-write/BLE control tools exist.
            for tool in decls {
                #expect(AiWireJSON.parseJSONObjectString(tool.parametersJSONSchema) != nil)
                #expect(!tool.name.contains("start_extraction"))
                #expect(!tool.name.contains("stop_extraction"))
                #expect(!tool.name.hasPrefix("save_"))
                #expect(!tool.name.hasPrefix("delete_"))
                #expect(!tool.name.hasPrefix("write_"))
                if tool.name.contains("delete_") || tool.name.contains("cleanup") || tool.name.contains("adjust") {
                    #expect(tool.name.hasPrefix("propose_"))
                }
            }
        }

        // Direct invocation of web_search under non-DeepSeek profiles MUST return unavailable with ZERO calls.
        let searchCalls = AtomicBox<Int>(0)
        struct StubSearch: AiWebSearchPerforming {
            let counter: AtomicBox<Int>
            func search(
                query: String,
                maxResults: Int,
                profileId: String,
                expectedRevision: UInt64,
                timeoutSeconds: TimeInterval,
                sendPermit: @escaping @Sendable () -> Bool
            ) async throws -> [AiWebSearchResult] {
                counter.modify { $0 += 1 }
                return [AiWebSearchResult(title: "T", url: "https://example.com", snippet: "S")]
            }
        }

        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: DomainEditorDraftTokens())
        let registry = AiToolRegistry(
            dataSource: ds,
            webSearchClient: StubSearch(counter: searchCalls)
        )

        for nonDS in [openAI, claude, gemini] {
            let res = await registry.execute(
                call: AiToolCall(id: "ws-1", name: "web_search", argumentsJSON: #"{"query":"espresso"}"#),
                context: AiToolExecutionContext(profile: nonDS)
            )
            #expect(res.isError == true)
            let obj = try parseJSON(res.contentJSON)
            #expect(obj["status"] as? String == "unavailable")
        }
        #expect(searchCalls.get() == 0)
    }

    // MARK: - 2. Curves, CustomCurveDocument & present_curve_cards Atomic Fingerprint Verification

    @Test("curvesDetailAndPresentCurveCardsEnforceAtomicFingerprintVerificationWritesFalseAndClear")
    func curvesDetailAndPresentCurveCardsEnforceAtomicFingerprintVerificationWritesFalseAndClear() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-cards")
        defer { try? FileManager.default.removeItem(at: base) }

        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: DomainEditorDraftTokens())
        let curve = sampleEditableCurve()
        try await ds.curveStore.save(curve)

        let registry = AiToolRegistry(dataSource: ds)
        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        let ctx = AiToolExecutionContext(profile: profile)
        await registry.beginTurn()

        // 1. Hallucinated curveId before running `curves` is rejected.
        let unverifiedRes = await registry.execute(
            call: AiToolCall(
                id: "p0",
                name: "present_curve_cards",
                argumentsJSON: #"{"cards":[{"curveId":"factory-v3-001","reason":"hallucinated"}]}"#
            ),
            context: ctx
        )
        let unverifiedObj = try parseJSON(unverifiedRes.contentJSON)
        #expect(unverifiedObj["status"] as? String == "invalid_arguments")
        #expect(unverifiedObj["writes"] as? Bool == false)
        #expect(await registry.curveCardCollector.currentPresentedCards().isEmpty)

        // 2. Discover candidates via `curves` tool.
        let curvesRes = await registry.execute(
            call: AiToolCall(id: "c1", name: "curves", argumentsJSON: #"{"query":"","limit":10}"#),
            context: ctx
        )
        #expect((try parseJSON(curvesRes.contentJSON))["status"] as? String == "available")
        #expect(await registry.curveCardCollector.candidateCount() >= 2)

        // 3. Present verified cards -> writes: false, atomic update.
        let presentArgs = """
        {"cards":[{"curveId":"\(curve.id)","reason":"适合中浅烘"},{"curveId":"factory-v3-001","reason":"经典意式"}]}
        """
        let presentRes = await registry.execute(
            call: AiToolCall(id: "p1", name: "present_curve_cards", argumentsJSON: presentArgs),
            context: ctx
        )
        let presentObj = try parseJSON(presentRes.contentJSON)
        #expect(presentObj["status"] as? String == "presented")
        #expect((presentObj["count"] as? NSNumber)?.intValue == 2)
        #expect(presentObj["writes"] as? Bool == false)
        #expect(await registry.curveCardCollector.currentPresentedCards().map(\.id) == [curve.id, "factory-v3-001"])

        // 4. Mutate custom curve mid-turn -> fingerprint mismatch rejects ENTIRE batch atomically!
        var updatedCurve = sampleEditableCurve(id: curve.id, name: "Changed Temperature")
        updatedCurve = CustomCurveDocument(
            id: curve.id,
            name: "Changed Temperature",
            temperatureC: 95,
            targetHundredthsGram: curve.targetHundredthsGram,
            controlMode: curve.controlMode,
            stages: curve.stages,
            totalWaterLimitMl: curve.totalWaterLimitMl,
            configuration: curve.configuration
        )
        try await ds.curveStore.save(updatedCurve)

        let staleRes = await registry.execute(
            call: AiToolCall(id: "p2", name: "present_curve_cards", argumentsJSON: presentArgs),
            context: ctx
        )
        let staleObj = try parseJSON(staleRes.contentJSON)
        #expect(staleObj["status"] as? String == "stale_candidate")
        #expect(staleObj["writes"] as? Bool == false)
        // Previous presented list stays intact (atomic rejection).
        #expect(await registry.curveCardCollector.currentPresentedCards().count == 2)

        // 5. Empty array `{"cards":[]}` clears presented cards atomically.
        let clearRes = await registry.execute(
            call: AiToolCall(id: "p3", name: "present_curve_cards", argumentsJSON: #"{"cards":[]}"#),
            context: ctx
        )
        #expect((try parseJSON(clearRes.contentJSON))["status"] as? String == "presented")
        #expect(await registry.curveCardCollector.currentPresentedCards().isEmpty)

        // 6. `custom_curve_document` supports both draft-* (local editable) and factory-v3-* (copyTemplate + fingerprint).
        let draftDocRes = await registry.execute(
            call: AiToolCall(id: "d1", name: "custom_curve_document", argumentsJSON: #"{"id":"\#(curve.id)"}"#),
            context: ctx
        )
        let draftDocObj = try parseJSON(draftDocRes.contentJSON)
        #expect(draftDocObj["origin"] as? String == "local")
        #expect(draftDocObj["status"] as? String == "available")

        let factoryDocRes = await registry.execute(
            call: AiToolCall(id: "d2", name: "custom_curve_document", argumentsJSON: #"{"id":"factory-v3-001"}"#),
            context: ctx
        )
        let factoryDocObj = try parseJSON(factoryDocRes.contentJSON)
        #expect(factoryDocObj["origin"] as? String == "factory")
        #expect(factoryDocObj["readOnly"] as? Bool == true)
        #expect((factoryDocObj["sourceFingerprint"] as? String)?.count == 64)
        let copyTemplate = try #require(factoryDocObj["copyTemplate"] as? [String: Any])
        #expect(copyTemplate["id"] == nil)
    }

    // MARK: - 3. Extraction Samples 12-Column Wire Stability on v5 Lever Shots & Scope Isolation

    @Test("extractionSamplesStays12ColumnsOnV5LeverShotsAndEnforcesScopeIsolation")
    func extractionSamplesStays12ColumnsOnV5LeverShotsAndEnforcesScopeIsolation() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-samples")
        defer { try? FileManager.default.removeItem(at: base) }

        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: DomainEditorDraftTokens())
        try await ds.journal.observe(
            BrewJournalObservation(
                id: "shot-v5-lever",
                curveId: ShotHistoryStore.manualCurveId,
                startedAtMs: 1_740_000_000_000,
                status: .ended,
                slot: 6
            )
        )
        let points: [ShotPoint] = (0..<4).map { (idx: Int) -> ShotPoint in
            let elapsedMs = Int64(idx) * 500
            let pressure = 20 + idx * 15
            let water = idx * 10
            let weight = idx * 150
            let beverage = idx * 140
            let leverOpening = idx * 25
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: 20,
                waterTenthsMl: water,
                temperatureHundredthsC: 9300,
                weightHundredthsGram: weight,
                scaleFlowHundredths: 120,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: beverage,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 0,
                leverOpeningPercent: leverOpening
            )
        }
        try await ds.shotStore.saveSamples(id: "shot-v5-lever", points: points)

        let registry = AiToolRegistry(dataSource: ds)
        let claude = AiProviderProfile(
            id: "claude-samples",
            name: "Claude",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )

        let okRes = await registry.execute(
            call: AiToolCall(id: "s1", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-v5-lever","offset":0,"limit":10}"#),
            context: AiToolExecutionContext(profile: claude)
        )
        let root = try parseJSON(okRes.contentJSON)
        #expect(root["status"] as? String == "available")
        let columns = try #require(root["columns"] as? [String])
        #expect(columns.count == 12)
        let rows = try #require(root["rows"] as? [[Any]])
        #expect(rows.count == 4)
        #expect(rows.allSatisfy { $0.count == 12 })

        // Scope isolation via selectedHistoryId rejects another shotId cleanly.
        let blockedRes = await registry.execute(
            call: AiToolCall(id: "s2", name: "extraction_samples", argumentsJSON: #"{"shotId":"shot-v5-lever"}"#),
            context: AiToolExecutionContext(
                profile: claude,
                scope: AiReadOnlyToolScope(selectedHistoryId: "different-shot")
            )
        )
        #expect((try parseJSON(blockedRes.contentJSON))["status"] as? String == "not_found")

        // Explicit authorizedShotId grants access cleanly.
        try await ds.shotStore.saveSamples(id: "auth-only-shot", points: points)
        let authRes = await registry.execute(
            call: AiToolCall(id: "s3", name: "extraction_samples", argumentsJSON: #"{"shotId":"auth-only-shot"}"#),
            context: AiToolExecutionContext(
                profile: claude,
                scope: AiReadOnlyToolScope(authorizedShotId: "auth-only-shot")
            )
        )
        #expect((try parseJSON(authRes.contentJSON))["status"] as? String == "available")
    }

    // MARK: - 4. DeepSeek Web Search 4-Call Recoverable Cap & Public URL Filtering

    @Test("deepSeekWebSearchEnforces4CallRecoverableBudgetAndFiltersNonPublicUrls")
    func deepSeekWebSearchEnforces4CallRecoverableBudgetAndFiltersNonPublicUrls() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-search")
        defer { try? FileManager.default.removeItem(at: base) }

        let routeId = "tools-web-search-\(UUID().uuidString)"
        defer { AiStubURLProtocol.unregister(routeId: routeId) }

        let keyStore = AiKeyStore(vault: InMemoryCredentialVault(), preferencesDirectory: sandbox.preferencesDirectory)
        let dsProfile = AiProviderPresetCatalog.defaultDeepSeekProfile(model: .flash)
        try keyStore.save(apiKey: "sk-deepseek-search-1111", forProfileId: dsProfile.id)
        let rev = keyStore.revision

        let transport = AiSafeTransport(
            keyStore: keyStore,
            protocolClasses: [AiStubURLProtocol.self],
            extraStaticHeaders: [AiStubURLProtocol.routeHeaderName: routeId]
        )

        AiStubURLProtocol.register(routeId: routeId) { _ in
            let responseJSON = """
            {
              "results": [
                {"title": "Good Public", "url": "https://example.com/coffee-guide", "snippet": "Public guide"},
                {"title": "LAN IP", "url": "http://192.168.1.50/admin", "snippet": "Blocked"},
                {"title": "Metadata", "url": "http://169.254.169.254/latest", "snippet": "Blocked"},
                {"title": "Localhost", "url": "http://localhost/secret", "snippet": "Blocked"},
                {"title": "Userinfo", "url": "https://user:pass@example.com/x", "snippet": "Blocked"},
                {"title": "Custom Port", "url": "https://example.com:8443/x", "snippet": "Blocked"}
              ]
            }
            """
            return .data(statusCode: 200, headers: ["Content-Type": "application/json"], body: Data(responseJSON.utf8))
        }

        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: DomainEditorDraftTokens())
        let registry = AiToolRegistry(
            dataSource: ds,
            webSearchClient: AiWebSearchClient(transport: transport)
        )
        await registry.beginTurn()

        let ctx = AiToolExecutionContext(profile: dsProfile, expectedRevision: rev)
        for idx in 1...4 {
            let res = await registry.execute(
                call: AiToolCall(id: "ws-\(idx)", name: "web_search", argumentsJSON: #"{"query":"gesha dial in \#(idx)"}"#),
                context: ctx
            )
            #expect(res.isError == false)
            let obj = try parseJSON(res.contentJSON)
            #expect(obj["status"] as? String == "available")
            #expect(obj["untrustedWebContent"] as? Bool == true)
            let results = try #require(obj["results"] as? [[String: Any]])
            #expect(results.count == 1)
            #expect(results[0]["url"] as? String == "https://example.com/coffee-guide")
        }

        // 5th search MUST stop with recoverable `search_budget_exhausted` and ZERO 5th HTTP request!
        let fifth = await registry.execute(
            call: AiToolCall(id: "ws-5", name: "web_search", argumentsJSON: #"{"query":"fifth search"}"#),
            context: ctx
        )
        #expect(fifth.isError == false)
        let fifthObj = try parseJSON(fifth.contentJSON)
        #expect(fifthObj["status"] as? String == "search_budget_exhausted")
        #expect(AiStubURLProtocol.recordedRequests(for: routeId).count == 4)
    }

    // MARK: - 5. All 4 Proposal Tools, Quotas (<=1 Curve, <=2 Action, <=1/Domain, requires_cancel) & Zero Direct Writes

    @Test("allFourProposalToolsReturnAwaitingEditorEnforceQuotasRequiresCancelZeroDirectWritesAndCancelAll")
    func allFourProposalToolsReturnAwaitingEditorEnforceQuotasRequiresCancelZeroDirectWritesAndCancelAll() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-proposals")
        defer { try? FileManager.default.removeItem(at: base) }

        let tokens = DomainEditorDraftTokens()
        let coordinators = AiProposalSessionCoordinators(draftTokens: tokens)
        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: tokens)
        let registry = AiToolRegistry(dataSource: ds, proposals: coordinators)
        await registry.beginTurn()

        // Seed initial domain state (so we can prove zero direct writes occur on proposal calls!).
        let existingBatch = BeanBatch(id: "batch-1", bean: Bean(id: "bean-1", name: "Ethiopia Guji"), initialMg: 250_000)
        _ = try await ds.inventory.addBatch(eventId: "seed-1", batch: existingBatch)
        try await ds.metadata.setFlavor(beanId: "bean-1", rawFlavor: "白桃")
        try await ds.journal.observe(
            BrewJournalObservation(id: "shot-1", curveId: "factory-v3-001", startedAtMs: 1_740_000_100_000, status: .ended)
        )

        // Execute proposals under a NON-DeepSeek provider (Anthropic Claude) to prove all 4 work across providers!
        let claude = AiProviderProfile(
            id: "claude-prop",
            name: "Claude",
            protocolKind: .anthropicNative,
            baseURL: "https://api.anthropic.com",
            modelId: "claude-sonnet-4-20250514",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        let ctx = AiToolExecutionContext(profile: claude)

        // Read-Before-Mutate: read bean_inventory and extraction_history first so existing IDs are authorized.
        _ = await registry.execute(call: AiToolCall(id: "r-beans", name: "bean_inventory", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "r-hist", name: "extraction_history", argumentsJSON: "{}"), context: ctx)

        // 1. Curve proposal #1 -> awaiting_editor, saved: false (ZERO disk writes!)
        var curveObj = try JSONSerialization.jsonObject(with: Data(sampleEditableCurve(name: "Claude Curve").encode().utf8)) as! [String: Any]
        curveObj.removeValue(forKey: "id")
        let curveArgs = String(decoding: try JSONSerialization.data(withJSONObject: ["operation": "create", "curve": curveObj]), as: UTF8.self)
        let c1 = await registry.execute(
            call: AiToolCall(id: "pc1", name: "propose_custom_curve", argumentsJSON: curveArgs),
            context: ctx
        )
        #expect(c1.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        #expect(await ds.curveStore.list().isEmpty) // Zero direct write!

        // 2. Curve proposal #2 in same turn/while pending -> requires_cancel!
        let c2 = await registry.execute(
            call: AiToolCall(id: "pc2", name: "propose_custom_curve", argumentsJSON: curveArgs),
            context: ctx
        )
        let c2Obj = try #require(AiWireJSON.parseJSONObjectString(c2.contentJSON))
        #expect(c2Obj["status"] as? String == "requires_cancel")
        #expect(c2Obj["saved"] as? Bool == false)

        // 3. Action proposal #1 (Bean edit) -> awaiting_editor, saved: false
        let b1 = await registry.execute(
            call: AiToolCall(
                id: "pb1",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-1","roaster":"Grid Coffee","defaultCurveId":"factory-v3-001"}"#
            ),
            context: ctx
        )
        #expect(b1.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        #expect(await ds.metadata.metadataOf("bean-1").roaster.isEmpty) // Zero direct write!

        // 4. Identical duplicate proposal fingerprint -> requires_cancel!
        let bDup = await registry.execute(
            call: AiToolCall(
                id: "pb1-dup",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-1","roaster":"Grid Coffee","defaultCurveId":"factory-v3-001"}"#
            ),
            context: ctx
        )
        let bDupObj = try #require(AiWireJSON.parseJSONObjectString(bDup.contentJSON))
        #expect(bDupObj["status"] as? String == "requires_cancel")
        #expect(bDupObj["saved"] as? Bool == false)

        // 4b. Distinct second Bean proposal now coexists (up to 6 non-curve action cards/turn)!
        let b2 = await registry.execute(
            call: AiToolCall(
                id: "pb2",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"create_bean_batch","beanName":"Another Bean","initialGrams":200}"#
            ),
            context: ctx
        )
        #expect(b2.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        // 5. Action proposal #3 (High-pressure Sequence > 2.0 bar) -> awaiting_editor, flags channeling risk!
        let seqCurveObj = try JSONSerialization.jsonObject(with: Data(sampleEditableCurve(name: "HighP Step").encode().utf8))
        let seqArgsData = try JSONSerialization.data(withJSONObject: [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "High Pressure Seq",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": NSNull(),
                        "stepName": "Step 1",
                        "curve": seqCurveObj,
                        "repeatCount": 2,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ],
        ])
        let s1 = await registry.execute(
            call: AiToolCall(
                id: "ps1",
                name: "propose_curve_sequence",
                argumentsJSON: String(decoding: seqArgsData, as: UTF8.self)
            ),
            context: ctx
        )
        #expect(s1.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        #expect(await ds.sequenceStore.list().isEmpty) // Zero direct write!

        // Verify channeling risk flag > 2.0 bar surfaced on staged sequence proposal!
        let snapAfter3Actions = await coordinators.snapshot()
        #expect(snapAfter3Actions.pendingCurve != nil)
        #expect(snapAfter3Actions.pendingActions.count == 3)
        let stagedSeq = snapAfter3Actions.pendingActions.first(where: { $0.domain == .sequence })
        if case .sequence(let seqProp) = stagedSeq?.typedProposal {
            #expect(seqProp.hasHighPressureChannelingRisk == true)
        } else {
            Issue.record("Expected staged sequence proposal with channeling risk")
        }

        // 6. Fill remaining 2 action card slots (1 pending curve + 5 actions = 6 total) -> 7th card blocked with requires_cancel!
        for extraIdx in 1...2 {
            let extra = await registry.execute(
                call: AiToolCall(
                    id: "pb-extra-\(extraIdx)",
                    name: "propose_bean_entry",
                    argumentsJSON: #"{"operation":"create_bean_batch","beanName":"Extra Bean \#(extraIdx)","initialGrams":150}"#
                ),
                context: ctx
            )
            #expect(extra.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        }
        let rBlocked = await registry.execute(
            call: AiToolCall(
                id: "pr1",
                name: "propose_brew_review",
                argumentsJSON: #"{"shotId":"shot-1","rating":5,"taste":"干净甜感"}"#
            ),
            context: ctx
        )
        let rBlockedObj = try #require(AiWireJSON.parseJSONObjectString(rBlocked.contentJSON))
        #expect(rBlockedObj["status"] as? String == "requires_cancel")
        #expect(rBlockedObj["saved"] as? Bool == false)

        // 7. cancelAll() clears all pending proposals & invalidates all staged DomainEditorDraftTokens!
        let curveToken = try #require(snapAfter3Actions.pendingCurve?.draftToken)
        let beanToken = try #require(snapAfter3Actions.pendingActions.first(where: { $0.domain == .bean })?.draftToken)
        let seqToken = try #require(stagedSeq?.draftToken)

        #expect(await tokens.isCurveAvailable(token: curveToken) == true)
        #expect(await tokens.isBeanAvailable(token: beanToken) == true)
        #expect(await tokens.isSequenceAvailable(token: seqToken) == true)

        await coordinators.cancelAll()
        #expect(await coordinators.snapshot().totalPendingCount == 0)
        #expect(await tokens.isCurveAvailable(token: curveToken) == false)
        #expect(await tokens.isBeanAvailable(token: beanToken) == false)
        #expect(await tokens.isSequenceAvailable(token: seqToken) == false)

        // After cancelAll() & beginTurn(), re-reading extraction_history unlocks brew review proposal!
        await registry.beginTurn()
        _ = await registry.execute(call: AiToolCall(id: "r-hist-2", name: "extraction_history", argumentsJSON: "{}"), context: ctx)
        let rOk = await registry.execute(
            call: AiToolCall(
                id: "pr2",
                name: "propose_brew_review",
                argumentsJSON: #"{"shotId":"shot-1","rating":5,"taste":"干净甜感"}"#
            ),
            context: ctx
        )
        #expect(rOk.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)
        #expect(await ds.journal.find(id: "shot-1")?.notes.rating == nil) // Zero direct write!
    }

    // MARK: - 6. Screenshot Transcription (Duplicate Keys, Untrusted Attachment ID, Schema-3 Mapping)

    @Test("screenshotTranscriptionRejectsDuplicateKeysUntrustedAttachmentAndMapsSchema3")
    func screenshotTranscriptionRejectsDuplicateKeysUntrustedAttachmentAndMapsSchema3() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-screenshot")
        defer { try? FileManager.default.removeItem(at: base) }

        let tokens = DomainEditorDraftTokens()
        let coordinators = AiProposalSessionCoordinators(draftTokens: tokens)
        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: tokens)
        let registry = AiToolRegistry(dataSource: ds, proposals: coordinators)
        await registry.beginTurn()

        let gemini = AiProviderProfile(
            id: "gemini-ss",
            name: "Gemini",
            protocolKind: .geminiNative,
            baseURL: "https://generativelanguage.googleapis.com",
            modelId: "gemini-2.5-flash",
            supportsVision: true,
            supportsReasoningEffort: true
        )

        let validScreenshotJSON = """
        {
          "operation": "transcribe_screenshot",
          "transcription": {
            "sourceAttachmentId": "att-img-trusted",
            "name": "HOYI 变流截图",
            "mode": "flow",
            "logic": "ls",
            "firstStageUnit": "bar",
            "temperatureC": 93,
            "totalWaterMl": 45,
            "targetWeightG": 36.0,
            "compensationG": 0.5,
            "preinfusionSeconds": 5,
            "firstDurationSeconds": 6,
            "stages": [
              {"target": 2.5, "unit": "bar", "waterMl": 15},
              {"target": 2.2, "unit": "ml_per_second", "waterMl": 30}
            ]
          }
        }
        """

        // 1. Disguised duplicate "operation" key rejected!
        let duplicateOpJSON = """
        {
          "operation": "transcribe_screenshot",
          "operation": "create",
          "curve": {}
        }
        """
        let dupRes = await registry.execute(
            call: AiToolCall(id: "ss-dup", name: "propose_custom_curve", argumentsJSON: duplicateOpJSON),
            context: AiToolExecutionContext(
                profile: gemini,
                scope: AiReadOnlyToolScope(availableImageIds: ["att-img-trusted"])
            )
        )
        #expect(dupRes.isError == true)
        let dupObj = try #require(AiWireJSON.parseJSONObjectString(dupRes.contentJSON))
        #expect(dupObj["status"] as? String == "invalid_arguments")
        #expect(dupObj["saved"] as? Bool == false)

        // 2. Untrusted sourceAttachmentId rejected!
        let untrustedRes = await registry.execute(
            call: AiToolCall(id: "ss-untrusted", name: "propose_custom_curve", argumentsJSON: validScreenshotJSON),
            context: AiToolExecutionContext(
                profile: gemini,
                scope: AiReadOnlyToolScope(availableImageIds: ["different-img"])
            )
        )
        #expect(untrustedRes.isError == true)
        let untrustedObj = try #require(AiWireJSON.parseJSONObjectString(untrustedRes.contentJSON))
        #expect(untrustedObj["status"] as? String == "invalid_arguments")
        #expect(untrustedObj["saved"] as? Bool == false)

        // 3. Valid trusted screenshot maps deterministically to schema-3 document validated in both scale modes!
        let okRes = await registry.execute(
            call: AiToolCall(id: "ss-ok", name: "propose_custom_curve", argumentsJSON: validScreenshotJSON),
            context: AiToolExecutionContext(
                profile: gemini,
                scope: AiReadOnlyToolScope(availableImageIds: ["att-img-trusted"])
            )
        )
        #expect(okRes.isError == false)
        #expect(okRes.contentJSON == #"{"status":"awaiting_editor","saved":false}"#)

        let pending = try #require(await coordinators.snapshot().pendingCurve)
        #expect(pending.proposal.operation == .transcribeScreenshot)
        #expect(pending.proposal.sourceAttachmentId == "att-img-trusted")
        #expect(pending.proposal.after.controlMode == .flow)
        #expect(pending.proposal.after.configuration?.variableFlowLogic == true)
        #expect(pending.proposal.after.configuration?.pressureLogic == false)
        #expect(pending.proposal.after.configuration?.firstSegmentFlowMode == false)
        #expect(pending.proposal.after.configuration?.inactiveStages.count == 2)
        #expect(pending.proposal.after.targetHundredthsGram == 3600)
        #expect(pending.proposal.after.configuration?.compensationHundredthsGram == 50)
    }

    // MARK: - 7. Anti-ABA Rejection on Stale Revision, 25-Field Bean Baseline, Invalid defaultCurveId & Modified Review Notes

    @Test("antiABARejectsInvalidDefaultCurveIdStaleCurveRevisionModifiedBeanBaselineAndModifiedReviewNotes")
    func antiABARejectsInvalidDefaultCurveIdStaleCurveRevisionModifiedBeanBaselineAndModifiedReviewNotes() async throws {
        let (base, sandbox) = try makeSandbox(prefix: "m5b-tools-aba")
        defer { try? FileManager.default.removeItem(at: base) }

        let tokens = DomainEditorDraftTokens()
        let coordinators = AiProposalSessionCoordinators(draftTokens: tokens)
        let ds = try FixtureDataSource(sandbox: sandbox, draftTokens: tokens)
        let registry = AiToolRegistry(dataSource: ds, proposals: coordinators)
        await registry.beginTurn()

        let existingCurve = sampleEditableCurve(name: "Base Curve")
        try await ds.curveStore.save(existingCurve)

        let existingBatch = BeanBatch(id: "batch-aba", bean: Bean(id: "bean-aba", name: "Kenya SL28"), initialMg: 250_000)
        _ = try await ds.inventory.addBatch(eventId: "seed-aba", batch: existingBatch)
        try await ds.metadata.setFlavor(beanId: "bean-aba", rawFlavor: "黑莓")

        try await ds.journal.observe(
            BrewJournalObservation(id: "shot-aba", curveId: "factory-v3-001", startedAtMs: 1_740_000_200_000, status: .ended)
        )

        let profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        let ctx = AiToolExecutionContext(profile: profile)

        // Read-Before-Mutate: read curves, bean_inventory, and extraction_history in same turn.
        _ = await registry.execute(call: AiToolCall(id: "aba-r-curves", name: "curves", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "aba-r-beans", name: "bean_inventory", argumentsJSON: "{}"), context: ctx)
        _ = await registry.execute(call: AiToolCall(id: "aba-r-hist", name: "extraction_history", argumentsJSON: "{}"), context: ctx)

        // 1. Invalid defaultCurveId (unknown draft UUID & empty string) rejected cleanly.
        let badCurveId1 = await registry.execute(
            call: AiToolCall(
                id: "bad-dc1",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-aba","defaultCurveId":"draft-99999999-9999-4999-8999-999999999999"}"#
            ),
            context: ctx
        )
        let badCurveId1Obj = try #require(AiWireJSON.parseJSONObjectString(badCurveId1.contentJSON))
        #expect(badCurveId1Obj["status"] as? String == "invalid_arguments")
        #expect(badCurveId1Obj["saved"] as? Bool == false)

        let badCurveId2 = await registry.execute(
            call: AiToolCall(
                id: "bad-dc2",
                name: "propose_bean_entry",
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-aba","defaultCurveId":""}"#
            ),
            context: ctx
        )
        let badCurveId2Obj = try #require(AiWireJSON.parseJSONObjectString(badCurveId2.contentJSON))
        #expect(badCurveId2Obj["status"] as? String == "invalid_arguments")
        #expect(badCurveId2Obj["saved"] as? Bool == false)

        // 2. Stage valid curve replace, bean edit, and brew review proposals.
        var replaceCurveObj = try JSONSerialization.jsonObject(
            with: Data(sampleEditableCurve(id: existingCurve.id, name: "Replaced Curve").encode().utf8)
        ) as! [String: Any]
        replaceCurveObj.removeValue(forKey: "id")
        let replaceArgs = String(
            decoding: try JSONSerialization.data(withJSONObject: [
                "operation": "replace",
                "targetId": existingCurve.id,
                "curve": replaceCurveObj,
            ]),
            as: UTF8.self
        )
        #expect(
            (await registry.execute(call: AiToolCall(id: "c-rep", name: "propose_custom_curve", argumentsJSON: replaceArgs), context: ctx)).contentJSON
                == #"{"status":"awaiting_editor","saved":false}"#
        )
        #expect(
            (await registry.execute(
                call: AiToolCall(
                    id: "b-ed",
                    name: "propose_bean_entry",
                    argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-aba","roaster":"Manner","defaultCurveId":"factory-v3-001"}"#
                ),
                context: ctx
            )).contentJSON == #"{"status":"awaiting_editor","saved":false}"#
        )
        #expect(
            (await registry.execute(
                call: AiToolCall(
                    id: "r-ed",
                    name: "propose_brew_review",
                    argumentsJSON: #"{"shotId":"shot-aba","rating":3,"taste":"酸质明亮"}"#
                ),
                context: ctx
            )).contentJSON == #"{"status":"awaiting_editor","saved":false}"#
        )

        let snap = await coordinators.snapshot()
        let curvePending = try #require(snap.pendingCurve)
        let curveToken = try #require(curvePending.draftToken)
        let beanToken = try #require(snap.pendingActions.first(where: { $0.domain == .bean })?.draftToken)
        let reviewPending = try #require(snap.pendingActions.first(where: { $0.domain == .brewReview }))
        let reviewToken = try #require(reviewPending.draftToken)

        // 3. Trigger ABA mutation on CustomCurveStore (A -> B -> A) -> saveCurve MUST fail!
        try await ds.curveStore.save(sampleEditableCurve(id: existingCurve.id, name: "Intermediate"))
        try await ds.curveStore.save(existingCurve)
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await tokens.saveCurve(
                token: curveToken,
                edited: curvePending.proposal.after,
                store: ds.curveStore
            )
        }

        // 4. Mutate 25-field bean baseline -> commitBean MUST return false!
        try await ds.metadata.setFlavor(beanId: "bean-aba", rawFlavor: "柑橘")
        let beanCommitted = try await tokens.commitBean(token: beanToken) {}
        #expect(beanCommitted == false)

        // 5. Mutate BrewJournalStore notes -> saveReview MUST return false!
        try await ds.journal.editUserNotes(
            id: "shot-aba",
            notes: BrewJournalNotes(taste: "用户手动抢先修改")
        )
        if case .brewReview(let revProp) = reviewPending.typedProposal {
            let revCommitted = try await tokens.saveReview(
                token: reviewToken,
                edited: revProp.after,
                journal: ds.journal
            )
            #expect(revCommitted == false)
        } else {
            Issue.record("Expected brewReview typed proposal")
        }
    }
}
