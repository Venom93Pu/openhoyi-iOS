import Foundation
import Testing
@testable import HoyiAI
import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("M15 Trace-Verified AI Harness 2.0 (Dossier, <=0 Filter Guard, Compact Telemetry, Prompt Tightening)")
struct M15AiHarnessTests {
    // MARK: - Self-Contained Read-Only Test Double

    private actor HarnessFixtureDataSource: AiReadOnlyDataSource {
        let entries: [BrewJournalEntry]
        let samplesByShotId: [String: [ShotPoint]]
        let stageMarkersByShotId: [String: [ShotStageMarker]]
        let videoMetadataByShotId: [String: AiShotVideoReviewMetadata]
        let customCurves: [String: CustomCurveDocument]
        let beans: AiBeansReadOnlySnapshot
        let machineContext: DomainReadOnlyQuery.MachineContextSnapshot
        let pinnedGhostId: String?

        init(
            entries: [BrewJournalEntry],
            samplesByShotId: [String: [ShotPoint]],
            stageMarkersByShotId: [String: [ShotStageMarker]] = [:],
            videoMetadataByShotId: [String: AiShotVideoReviewMetadata] = [:],
            customCurves: [String: CustomCurveDocument] = [:],
            beans: AiBeansReadOnlySnapshot = AiBeansReadOnlySnapshot(),
            machineContext: DomainReadOnlyQuery.MachineContextSnapshot = DomainReadOnlyQuery.MachineContextSnapshot(
                serviceBound: true,
                connectionStatus: "connected",
                connectionState: "CONNECTED",
                settings: CoffeeSettings(
                    firmwareMajor: 1,
                    firmwareMinor: 1,
                    firmwarePatch: 6,
                    flags: 0x80,
                    brewTemperatureC: 93,
                    brewCompensationTenthsC: 10,
                    steamTemperatureC: 132,
                    standbyMinutes: 30,
                    standbyTemperatureC: 85,
                    cupCount: 42,
                    filterFlags: 1,
                    raw: ByteFrame([])
                ),
                settingsAgeMs: 250,
                weeklySleep: nil,
                sleepUnconfigured: true,
                alarmBits: 0
            ),
            pinnedGhostId: String? = nil
        ) {
            self.entries = entries
            self.samplesByShotId = samplesByShotId
            self.stageMarkersByShotId = stageMarkersByShotId
            self.videoMetadataByShotId = videoMetadataByShotId
            self.customCurves = customCurves
            self.beans = beans
            self.machineContext = machineContext
            self.pinnedGhostId = pinnedGhostId
        }

        func currentStatusSnapshot() async -> (
            machine: DomainReadOnlyQuery.MachineStatusSnapshot,
            scale: DomainReadOnlyQuery.ScaleStatusSnapshot
        ) {
            (
                DomainReadOnlyQuery.MachineStatusSnapshot(
                    connectionStatus: "connected",
                    connectionState: "CONNECTED",
                    telemetryAgeMs: 120,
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
                    batteryPercent: 90
                )
            )
        }

        func machineContextSnapshot() async -> DomainReadOnlyQuery.MachineContextSnapshot {
            machineContext
        }

        func curveSummaries() async -> [DomainReadOnlyQuery.CurveSummary] {
            customCurves.values.map(DomainReadOnlyQuery.fromDocument)
        }

        func customCurveDocument(id: String) async -> CustomCurveDocument? {
            customCurves[id]
        }

        func factoryCurve(id: String) async -> FactoryCurve? {
            try? BundledFactoryCurveCatalog.loadBundled().curve(id: id)
        }

        func beansSnapshot() async -> AiBeansReadOnlySnapshot {
            beans
        }

        func curveSequencesSnapshot() async -> AiCurveSequencesReadOnlySnapshot {
            AiCurveSequencesReadOnlySnapshot()
        }

        func curveSequenceDocument(id _: String) async -> CurveSequenceDocument? {
            nil
        }

        func extractionHistoryEntries() async -> [BrewJournalEntry] {
            entries
        }

        func loadExtractionSamples(shotId: String) async throws -> [ShotPoint] {
            samplesByShotId[shotId] ?? []
        }

        func pinnedGhostShotId() async -> String? {
            pinnedGhostId
        }

        func loadStageMarkers(shotId: String) async -> [ShotStageMarker] {
            stageMarkersByShotId[shotId] ?? []
        }

        func shotVideoReviewMetadata(shotId: String) async -> AiShotVideoReviewMetadata? {
            videoMetadataByShotId[shotId]
        }

        func validateCurveProposal(
            argumentsJSON _: String,
            availableImageIds _: Set<String>
        ) async throws -> DomainCustomCurveProposal {
            throw DomainProposalValidationError.unavailable("unused in M15 read-only harness test")
        }

        func validateSequenceProposal(argumentsJSON _: String) async throws -> DomainSequenceProposal {
            throw DomainProposalValidationError.unavailable("unused in M15 read-only harness test")
        }

        func validateBrewReviewProposal(
            argumentsJSON _: String,
            selectedHistoryId _: String?
        ) async throws -> DomainBrewReviewProposal {
            throw DomainProposalValidationError.unavailable("unused in M15 read-only harness test")
        }
    }

    // MARK: - Helpers

    private func parseJSONObject(_ raw: String) throws -> [String: Any] {
        let data = Data(raw.utf8)
        let parsed = try JSONSerialization.jsonObject(with: data)
        return try #require(parsed as? [String: Any])
    }

    /// Generates a deterministic 10 Hz shot with preinfusion, first drip (~7.2s), peak pressure
    /// (`peakPressureTenths` at index `peakPressureIndex`), optional transient channeling spike
    /// around `channelSpikeIndex`, and steady extraction through `count` points.
    private func makeRealisticShotPoints(
        count: Int,
        peakPressureTenths: Int = 96,
        peakPressureIndex: Int = 153,
        includeChannelSpikeAt spikeIndex: Int? = 225
    ) -> [ShotPoint] {
        var points: [ShotPoint] = []
        points.reserveCapacity(count)
        var waterTenths = 0
        var beverageHundredths = 0

        for idx in 0..<count {
            let elapsedMs = Int64(idx) * 100
            let pressureTenths: Int
            let flowTenths: Int

            if idx < 60 {
                // Pre-infusion ramp 0..6s
                pressureTenths = min(30, 10 + idx / 3)
                flowTenths = 18
            } else if idx == peakPressureIndex {
                pressureTenths = peakPressureTenths
                flowTenths = 16
            } else if let spikeIndex, (spikeIndex...(spikeIndex + 8)).contains(idx) {
                // Sharp conductance spike: pressure dips while water flow jumps cleanly
                pressureTenths = 68
                flowTenths = 48
            } else if idx < 110 {
                pressureTenths = 30 + (idx - 60) * 60 / 50
                flowTenths = 16
            } else {
                pressureTenths = 88
                flowTenths = 17
            }

            waterTenths += max(1, flowTenths / 10)
            if idx >= 71 {
                // Sustained >= 0.50 g beverage weight starting near 7.2s
                beverageHundredths += (idx == 71 ? 55 : 13)
            }

            points.append(
                ShotPoint(
                    elapsedMs: elapsedMs,
                    pressureTenthsBar: pressureTenths,
                    machineFlowTenthsMlPerSecond: flowTenths,
                    waterTenthsMl: waterTenths,
                    temperatureHundredthsC: 9320,
                    weightHundredthsGram: 12_000 + beverageHundredths,
                    scaleFlowHundredths: idx >= 71 ? 130 : 0,
                    brewing: true,
                    statusBits: 0x08,
                    beverageHundredthsGram: beverageHundredths,
                    beverageSource: .confirmed,
                    beverageSegmentId: 1
                )
            )
        }
        return points
    }

    private func makeOpenAIContext(selectedHistoryId: String? = nil) -> AiToolExecutionContext {
        let profile = AiProviderProfile(
            id: "openai-harness-test",
            name: "OpenAI Test",
            protocolKind: .openAICompatible,
            baseURL: "https://api.openai.com/v1",
            modelId: "gpt-5.4",
            supportsVision: true,
            supportsReasoningEffort: true
        )
        return AiToolExecutionContext(
            profile: profile,
            capabilities: profile.capabilities,
            scope: AiReadOnlyToolScope(selectedHistoryId: selectedHistoryId, capturedAtEpochMs: 1_760_000_500_000)
        )
    }

    // MARK: - 1. P0-1: extraction_history Normalizes <= 0 Timestamp Filters to nil

    @Test("extractionHistoryNormalizesZeroAndNegativeTimestampFiltersToNil")
    func extractionHistoryNormalizesZeroAndNegativeTimestampFiltersToNil() async throws {
        let shot1 = BrewJournalEntry(
            observation: BrewJournalObservation(
                id: "shot-old",
                curveId: "factory-v3-001",
                startedAtMs: 1_760_000_100_000,
                endedAtMs: 1_760_000_130_000,
                elapsedMs: 30_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_600,
                slot: 1
            ),
            notes: BrewJournalNotes(beanName: "Ethiopia Guji", notesUpdatedAtMs: 1_760_000_135_000)
        )
        let shot2 = BrewJournalEntry(
            observation: BrewJournalObservation(
                id: "shot-new",
                curveId: "factory-v3-001",
                startedAtMs: 1_760_000_300_000,
                endedAtMs: 1_760_000_328_000,
                elapsedMs: 28_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_750,
                slot: 1
            ),
            notes: BrewJournalNotes(beanName: "Kenya SL28", notesUpdatedAtMs: 1_760_000_330_000)
        )
        let ds = HarnessFixtureDataSource(entries: [shot2, shot1], samplesByShotId: [:])
        let registry = AiToolRegistry(dataSource: ds)
        let ctx = makeOpenAIContext()

        // 1. OpenAI strict schema filling omitted optional timestamps with 0 MUST NOT return 0 items.
        let zeroAll = await registry.execute(
            call: AiToolCall(
                id: "eh-zero-all",
                name: AiToolName.extractionHistory.rawValue,
                argumentsJSON: #"{"sinceMs":0,"untilMs":0,"updatedSinceMs":0}"#
            ),
            context: ctx
        )
        #expect(zeroAll.isError == false)
        let zeroAllObj = try parseJSONObject(zeroAll.contentJSON)
        #expect(zeroAllObj["status"] as? String == "available")
        #expect((zeroAllObj["total"] as? NSNumber)?.intValue == 2)
        #expect((zeroAllObj["items"] as? [[String: Any]])?.count == 2)

        // 2. Single untilMs=0 (the exact trace failure mode) returns all shots normally.
        let zeroUntil = await registry.execute(
            call: AiToolCall(
                id: "eh-zero-until",
                name: AiToolName.extractionHistory.rawValue,
                argumentsJSON: #"{"untilMs":0}"#
            ),
            context: ctx
        )
        #expect(zeroUntil.isError == false)
        let zeroUntilObj = try parseJSONObject(zeroUntil.contentJSON)
        #expect((zeroUntilObj["items"] as? [[String: Any]])?.count == 2)

        // 3. Negative timestamp bounds also normalize to nil.
        let negativeBounds = await registry.execute(
            call: AiToolCall(
                id: "eh-neg",
                name: AiToolName.extractionHistory.rawValue,
                argumentsJSON: #"{"sinceMs":-500,"untilMs":-1,"updatedSinceMs":-42}"#
            ),
            context: ctx
        )
        #expect(negativeBounds.isError == false)
        let negObj = try parseJSONObject(negativeBounds.contentJSON)
        #expect((negObj["items"] as? [[String: Any]])?.count == 2)

        // 4. Positive timestamp bounds still filter accurately, and inverted positive bounds still fail.
        let positiveFiltered = await registry.execute(
            call: AiToolCall(
                id: "eh-pos",
                name: AiToolName.extractionHistory.rawValue,
                argumentsJSON: #"{"sinceMs":1760000200000,"untilMs":1760000400000}"#
            ),
            context: ctx
        )
        #expect(positiveFiltered.isError == false)
        let posItems = try #require(try parseJSONObject(positiveFiltered.contentJSON)["items"] as? [[String: Any]])
        #expect(posItems.count == 1)
        #expect(posItems.first?["shotId"] as? String == "shot-new")

        let invertedPositive = await registry.execute(
            call: AiToolCall(
                id: "eh-inv",
                name: AiToolName.extractionHistory.rawValue,
                argumentsJSON: #"{"sinceMs":5000,"untilMs":1000}"#
            ),
            context: ctx
        )
        #expect(invertedPositive.isError == true)
        #expect(try parseJSONObject(invertedPositive.contentJSON)["status"] as? String == "invalid_arguments")
    }

    // MARK: - 2. P0-3: shot_review_dossier Single-Call Bundle, Scope Isolation & Read-Before-Propose

    @Test("shotReviewDossierReturnsCompleteBundleRespectsScopeAndRegistersSeenIds")
    func shotReviewDossierReturnsCompleteBundleRespectsScopeAndRegistersSeenIds() async throws {
        let curveId = "draft-11111111-1111-4111-8111-111111111111"
        let curve = CustomCurveDocument(
            id: curveId,
            name: "Turbo Bloom 93C",
            temperatureC: 93,
            targetHundredthsGram: 3_800,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 30, waterTenthsMl: 180),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 450),
            ],
            totalWaterLimitMl: 65
        )
        let bean = Bean(id: "bean-eth", name: "Ethiopia Worka")
        let batch = BeanBatch(id: "batch-eth-1", bean: bean, initialMg: 250_000)
        let beanSnap = AiBeansReadOnlySnapshot(
            batches: [BatchBalance(batch: batch, balanceMg: 214_000)],
            beanMetadata: [
                "bean-eth": BeanMetadata(
                    flavorNotes: "Jasmine, Peach, Bergamot",
                    displayName: "Ethiopia Worka Sakaro",
                    defaultCurveId: curveId,
                    roaster: "Test Roasters",
                    roastLevel: "light"
                ),
            ],
            batchMetadata: [:],
            todayEpochDay: 20_350,
            curveNames: [curveId: curve.name],
            events: [
                InventoryEvent(
                    eventId: BeanPreparationStore.consumeEventId(shotId: "shot-main"),
                    batchId: "batch-eth-1",
                    deltaMg: -18_000,
                    balanceMg: 214_000,
                    kind: .consume,
                    occurredAtEpochMs: 1_760_000_300_000
                ),
            ]
        )

        let mainEntry = BrewJournalEntry(
            observation: BrewJournalObservation(
                id: "shot-main",
                curveId: curveId,
                startedAtMs: 1_760_000_300_000,
                endedAtMs: 1_760_000_336_000,
                elapsedMs: 36_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_820,
                observedMachineElapsedSeconds: 36,
                slot: 7
            ),
            notes: BrewJournalNotes(
                beanId: "bean-eth",
                beanName: "Ethiopia Worka",
                doseMg: 18_000,
                grind: "18 clicks",
                taste: "Clean floral sweetness with slight tail astringency",
                nextAdjustment: "Coarsen 0.5 click",
                rating: 5,
                notesUpdatedAtMs: 1_760_000_340_000
            )
        )
        let peerEntry = BrewJournalEntry(
            observation: BrewJournalObservation(
                id: "shot-peer",
                curveId: curveId,
                startedAtMs: 1_760_000_100_000,
                endedAtMs: 1_760_000_135_000,
                elapsedMs: 35_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_790,
                observedMachineElapsedSeconds: 35,
                slot: 7
            ),
            notes: BrewJournalNotes(beanId: "bean-eth", doseMg: 18_000)
        )

        let mainPoints = makeRealisticShotPoints(count: 360, peakPressureTenths: 95, peakPressureIndex: 145)
        let peerPoints = makeRealisticShotPoints(count: 350, peakPressureTenths: 91, peakPressureIndex: 140, includeChannelSpikeAt: nil)
        let markers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: "Pre-infusion 3.0 bar"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 6_500, summary: "Main 9.0 bar"),
        ]
        let videoMeta = AiShotVideoReviewMetadata(
            hasVideo: true,
            timelineCalibrated: true,
            clipDurationSeconds: 34.2,
            effectiveOffsetSeconds: -1.35,
            keyframeTimestampsSeconds: [14.2, 2.1, 7.4, 18.0, 22.5, 27.0, 31.2, 4.8, 10.6]
        )

        let ds = HarnessFixtureDataSource(
            entries: [mainEntry, peerEntry],
            samplesByShotId: [
                "shot-main": mainPoints,
                "shot-peer": peerPoints,
            ],
            stageMarkersByShotId: ["shot-main": markers],
            videoMetadataByShotId: ["shot-main": videoMeta],
            customCurves: [curveId: curve],
            beans: beanSnap
        )
        let registry = AiToolRegistry(dataSource: ds)
        await registry.beginTurn()

        let scopedCtx = makeOpenAIContext(selectedHistoryId: "shot-main")
        let result = await registry.execute(
            call: AiToolCall(
                id: "dossier-1",
                name: AiToolName.shotReviewDossier.rawValue,
                argumentsJSON: #"{"shotId":"shot-main"}"#
            ),
            context: scopedCtx
        )
        #expect(result.isError == false)
        let root = try parseJSONObject(result.contentJSON)
        #expect(root["status"] as? String == "available")
        #expect(root["dataOnly"] as? Bool == true)
        #expect(root["shotId"] as? String == "shot-main")

        // Verify all 8 single-call bundle sections.
        let shotObj = try #require(root["shot"] as? [String: Any])
        #expect(shotObj["curveId"] as? String == curveId)
        #expect(shotObj["beanId"] as? String == "bean-eth")
        #expect(shotObj["grind"] as? String == "18 clicks")
        #expect((shotObj["rating"] as? NSNumber)?.intValue == 5)
        let returnedMarkers = try #require(shotObj["stageMarkers"] as? [[String: Any]])
        #expect(returnedMarkers.count == 2)
        #expect((returnedMarkers[1]["elapsedMs"] as? NSNumber)?.int64Value == 6_500)

        let physicsObj = try #require(root[ShotPhysicsSummary.JSONKey.physicsDiagnostics] as? [String: Any])
        #expect(physicsObj[ShotPhysicsSummary.JSONKey.firstDripSeconds] as? NSNumber != nil)
        #expect(physicsObj[ShotPhysicsSummary.JSONKey.meanPuckResistance] as? NSNumber != nil)

        let consistencyObj = try #require(root[ShotConsistencyReport.JSONKey.consistencyReport] as? [String: Any])
        #expect(consistencyObj[ShotConsistencyReport.JSONKey.baselineKind] as? String == ConsistencyBaselineKind.recentCurveMedian.rawValue)
        let scoreNum = try #require(consistencyObj[ShotConsistencyReport.JSONKey.score] as? NSNumber)
        #expect((0...100).contains(scoreNum.intValue))

        let curveRecipeObj = try #require(root["curveRecipe"] as? [String: Any])
        #expect(curveRecipeObj["status"] as? String == "available")

        let beanDetailObj = try #require(root["beanDetail"] as? [String: Any])
        #expect(beanDetailObj["batchId"] as? String == "batch-eth-1")
        #expect(beanDetailObj["beanId"] as? String == "bean-eth")

        let telemetryObj = try #require(root["telemetry"] as? [String: Any])
        #expect(telemetryObj["status"] as? String == "available")
        #expect((telemetryObj["rawPointCount"] as? NSNumber)?.intValue == 360)
        #expect((telemetryObj["returnedPoints"] as? NSNumber)?.intValue == 180)
        #expect(telemetryObj["columns"] as? [String] == ExtractionSamplesProjection.compactTelemetryColumns)

        let machineObj = try #require(root["machineContext"] as? [String: Any])
        let settingsObj = try #require(machineObj["settings"] as? [String: Any])
        #expect((settingsObj["brewTargetC"] as? NSNumber)?.intValue == 93)

        let shotVideoObj = try #require(root["shotVideo"] as? [String: Any])
        #expect(shotVideoObj["hasVideo"] as? Bool == true)
        #expect(shotVideoObj["timelineCalibrated"] as? Bool == true)
        let keyframeSecs = try #require(shotVideoObj["keyframeTimestampsSeconds"] as? [NSNumber]).map(\.doubleValue)
        #expect(keyframeSecs.count == 9)
        #expect(keyframeSecs == keyframeSecs.sorted())
        #expect(keyframeSecs.contains(7.4))
        #expect(keyframeSecs.contains(14.2))

        // Verify selectedHistoryId isolation blocks querying another shot's dossier.
        let blocked = await registry.execute(
            call: AiToolCall(
                id: "dossier-blocked",
                name: AiToolName.shotReviewDossier.rawValue,
                argumentsJSON: #"{"shotId":"shot-peer"}"#
            ),
            context: scopedCtx
        )
        let blockedObj = try parseJSONObject(blocked.contentJSON)
        #expect(blockedObj["status"] as? String == "not_found")
        #expect(blockedObj["focusedShotId"] as? String == "shot-main")

        // Verify read-before-propose seen IDs were registered from the single dossier call.
        let seen = await registry.proposals.seenIDsSnapshot()
        #expect(seen.shotIds.contains("shot-main"))
        #expect(seen.beanIds.contains("bean-eth"))
        #expect(seen.batchIds.contains("batch-eth-1"))
        #expect(seen.curveIds.contains(curveId))

        // Subsequent propose_curve_meta succeeds without any redundant curves/custom_curve_document call.
        let proposeMeta = await registry.execute(
            call: AiToolCall(
                id: "meta-after-dossier",
                name: AiToolName.proposeCurveMeta.rawValue,
                argumentsJSON: #"{"curveId":"\#(curveId)","name":"Turbo Bloom 93C v2"}"#
            ),
            context: scopedCtx
        )
        #expect(proposeMeta.isError == false)
        #expect(try parseJSONObject(proposeMeta.contentJSON)["status"] as? String == "awaiting_editor")

        // Verify includeTelemetry=false omits rows cleanly & maxTelemetryPoints clamps to 30...300.
        let noTelemetry = await registry.execute(
            call: AiToolCall(
                id: "dossier-no-tel",
                name: AiToolName.shotReviewDossier.rawValue,
                argumentsJSON: #"{"shotId":"shot-main","includeTelemetry":false}"#
            ),
            context: scopedCtx
        )
        let noTelObj = try #require(try parseJSONObject(noTelemetry.contentJSON)["telemetry"] as? [String: Any])
        #expect(noTelObj["status"] as? String == "omitted")
        #expect((noTelObj["returnedPoints"] as? NSNumber)?.intValue == 0)

        let clampedLow = await registry.execute(
            call: AiToolCall(
                id: "dossier-low",
                name: AiToolName.shotReviewDossier.rawValue,
                argumentsJSON: #"{"shotId":"shot-main","maxTelemetryPoints":12}"#
            ),
            context: scopedCtx
        )
        let lowTelObj = try #require(try parseJSONObject(clampedLow.contentJSON)["telemetry"] as? [String: Any])
        #expect((lowTelObj["returnedPoints"] as? NSNumber)?.intValue == 30)

        // Verify uncalibrated AiShotVideoReviewMetadata strictly clears keyframeTimestampsSeconds.
        let uncalibratedMeta = AiShotVideoReviewMetadata(
            hasVideo: true,
            timelineCalibrated: false,
            clipDurationSeconds: 30.0,
            effectiveOffsetSeconds: nil,
            keyframeTimestampsSeconds: [5.0, 12.0]
        )
        #expect(uncalibratedMeta.timelineCalibrated == false)
        #expect(uncalibratedMeta.keyframeTimestampsSeconds.isEmpty)
    }

    // MARK: - 3. P0-2: compactColumnarTelemetry Preserves Milestones & Fits Comfortably Under 14 KiB

    @Test("compactColumnarTelemetryPreservesMilestonesAndStaysCompactFor400PointShot")
    func compactColumnarTelemetryPreservesMilestonesAndStaysCompactFor400PointShot() throws {
        let points = makeRealisticShotPoints(
            count: 400,
            peakPressureTenths: 98,
            peakPressureIndex: 153,
            includeChannelSpikeAt: 225
        )
        let analysis = ShotPhysicsDiagnostics.analyze(points: points)
        let compact = ExtractionSamplesProjection.compactColumnarTelemetry(
            points: points,
            maxSamples: 180,
            physicsAnalysis: analysis
        )

        #expect(compact["samplingStrategy"] as? String == "milestone_preserving_uniform")
        #expect((compact["totalRawPoints"] as? NSNumber)?.intValue == 400)
        #expect((compact["returnedPoints"] as? NSNumber)?.intValue == 180)
        #expect(compact["columns"] as? [String] == ["tMs", "p", "mf", "w", "temp", "sw", "sf", "bw"])

        let rows = try #require(compact["rows"] as? [[Any]])
        #expect(rows.count == 180)
        #expect(rows.allSatisfy { $0.count == 8 })

        let timestamps = try rows.map { row -> Int64 in
            try #require(row[0] as? NSNumber).int64Value
        }
        // Strictly chronological, first & last preserved.
        #expect(timestamps.first == points.first?.elapsedMs)
        #expect(timestamps.last == points.last?.elapsedMs)
        for i in 1..<timestamps.count {
            #expect(timestamps[i] > timestamps[i - 1])
        }

        // Peak pressure milestone (index 153 -> 15_300 ms, 9.8 bar) preserved verbatim.
        let peakRow = try #require(rows.first(where: { ($0[0] as? NSNumber)?.int64Value == 15_300 }))
        #expect(abs((try #require(peakRow[1] as? NSNumber).doubleValue) - 9.8) < 0.001)

        // First-drip milestone preserved.
        if let firstDripSec = analysis.summary.firstDripSeconds {
            let expectedMs = Int64((firstDripSec * 1_000.0).rounded())
            #expect(timestamps.contains(where: { abs($0 - expectedMs) <= 100 }))
        }

        // Detected channeling spike milestone preserved.
        if let spikeSec = analysis.summary.peakChannelSpikeSeconds {
            let expectedSpikeMs = Int64((spikeSec * 1_000.0).rounded())
            #expect(timestamps.contains(where: { abs($0 - expectedSpikeMs) <= 100 }))
        }

        // Serialized payload for a 400-point shot fits comfortably under 14 KiB.
        let jsonData = try JSONSerialization.data(withJSONObject: compact, options: [.sortedKeys])
        #expect(jsonData.count < 14 * 1_024)

        // Short shot (<= maxSamples) returns full points; empty shot returns empty strategy.
        let shortCompact = ExtractionSamplesProjection.compactColumnarTelemetry(points: Array(points.prefix(40)), maxSamples: 180)
        #expect(shortCompact["samplingStrategy"] as? String == "full")
        #expect((shortCompact["returnedPoints"] as? NSNumber)?.intValue == 40)

        let emptyCompact = ExtractionSamplesProjection.compactColumnarTelemetry(points: [], maxSamples: 180)
        #expect(emptyCompact["samplingStrategy"] as? String == "empty")
        #expect((emptyCompact["returnedPoints"] as? NSNumber)?.intValue == 0)
    }

    // MARK: - 4. P1-2 & Visual Feature #4: System Prompt Tightening, Tool Count & Calibrated Timestamps

    @Test("systemPromptMentionsShotReviewDossierCalibratedTimestampsAndAccurateLocalToolCount")
    func systemPromptMentionsShotReviewDossierCalibratedTimestampsAndAccurateLocalToolCount() throws {
        // Tool counts: 24 local tools (+ shot_review_dossier), 25 on DeepSeek Official.
        #expect(AiToolName.localToolNames.count == 24)
        #expect(AiToolName.deepSeekOfficialToolNames.count == 25)
        #expect(AiToolName.localToolNames.contains(.shotReviewDossier))

        let localCaps = AiProviderCapabilities(
            supportsVision: true,
            supportsReasoningEffort: true,
            supportsWebSearch: false,
            supportsCloudOcr: false,
            contextWindowTokens: 128_000
        )
        let deepSeekCaps = AiProviderPresetCatalog.defaultDeepSeekProfile().capabilities

        let localDecls = AiToolRegistry.toolDeclarations(for: localCaps)
        let deepSeekDecls = AiToolRegistry.toolDeclarations(for: deepSeekCaps)
        #expect(localDecls.count == AiToolName.localToolNames.count)
        #expect(deepSeekDecls.count == AiToolName.deepSeekOfficialToolNames.count)
        #expect(localDecls.contains(where: { $0.name == AiToolName.shotReviewDossier.rawValue }))

        let zhPrompt = AiPromptTemplates.buildSystemPrompt(
            capabilities: localCaps,
            selectedHistoryId: "shot-v15-01",
            localeIsZh: true
        )
        let enPrompt = AiPromptTemplates.buildSystemPrompt(
            capabilities: localCaps,
            selectedHistoryId: "shot-v15-01",
            localeIsZh: false
        )

        for prompt in [zhPrompt, enPrompt] {
            #expect(prompt.contains(AiToolName.shotReviewDossier.rawValue))
            #expect(prompt.contains("\(AiToolName.localToolNames.count)"))
            #expect(prompt.contains("timelineCalibrated: true"))
            #expect(prompt.contains("timelineCalibrated: false"))
            #expect(prompt.contains("#1..#9"))
            #expect(prompt.contains("7.4s"))
            #expect(prompt.contains("14.2s"))
            #expect(prompt.contains("shot-v15-01"))
            #expect(prompt.contains("dataOnly"))
            #expect(prompt.contains("awaiting_editor"))
        }
    }
}
