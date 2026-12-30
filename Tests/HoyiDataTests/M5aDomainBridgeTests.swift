import Foundation
import Testing
@testable import HoyiData
import HoyiProtocol
import HoyiSession

@Suite("M5a Task 5: Shared DomainBridge (ReadOnly, 12-Col Projection, Anti-ABA Proposals, Draft Tokens, ShotReviewAttempts)")
struct M5aDomainBridgeTests {
    private func makeTempDir(prefix: String = "hoyi-m5a-bridge") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSandbox(base: URL, mode: AppRuntimeMode = .mock) throws -> StorageSandbox {
        let sandbox = StorageSandbox(mode: mode, baseDirectory: base)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func parseJSONObject(_ json: String) throws -> [String: Any] {
        let data = Data(json.utf8)
        let obj = try JSONSerialization.jsonObject(with: data, options: [])
        return try #require(obj as? [String: Any])
    }

    private func sampleEditableCurve(
        id: String = "draft-11111111-1111-4111-8111-111111111111",
        name: String = "Balanced 9bar"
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

    // MARK: - 1. ExtractionSamplesProjection (Fixed 12 Columns on v5 Lever Shots, <= 32,000 Row-Aligned, Auth Isolation)

    @Test("extractionSamplesProjectionStays12ColumnsForV5LeverShotsAndRespects32kRowBudgetAndScope")
    func extractionSamplesProjectionStays12ColumnsForV5LeverShotsAndRespects32kRowBudgetAndScope() async throws {
        let dir = try makeTempDir(prefix: "m5a-proj")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let shotStore = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_740_000_000_000 })

        // Persist a v5 left-lever shot containing leverOpeningPercent (10th TSV column) + beverage + compensation sidecars
        let v5Points: [ShotPoint] = (0..<5).map { (idx: Int) -> ShotPoint in
            let elapsedMs = Int64(idx) * 500
            let pressure = 20 + idx * 15
            let water = idx * 12
            let weight = idx * 200
            let beverage = idx * 180
            let leverOpening = idx * 20
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: pressure,
                machineFlowTenthsMlPerSecond: 25,
                waterTenthsMl: water,
                temperatureHundredthsC: 9400,
                weightHundredthsGram: weight,
                scaleFlowHundredths: 150,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: beverage,
                beverageSource: .confirmed,
                beverageSegmentId: 0,
                brewCompensationTenthsC: 10, // display temp = 93.00°C
                leverOpeningPercent: leverOpening
            )
        }
        try await shotStore.saveSamples(id: "lever-shot-1", points: v5Points)
        let rawTSV = try String(contentsOf: sandbox.samplesDirectory.appendingPathComponent("samples-lever-shot-1.tsv"), encoding: .utf8)
        #expect(rawTSV.hasPrefix("# openhoyi-shot-points-v5\n"))

        let observations = [
            BrewJournalObservation(id: "lever-shot-1", curveId: ShotHistoryStore.manualCurveId, startedAtMs: 1_740_000_000_000, status: .ended, slot: 6),
        ]
        let loaded = try await shotStore.loadSamples(id: "lever-shot-1")

        let jsonStr = ExtractionSamplesProjection.read(
            shotId: "lever-shot-1",
            offset: 0,
            limit: 10,
            observations: { observations },
            loadSamples: { id in id == "lever-shot-1" ? loaded : [] }
        )
        let root = try parseJSONObject(jsonStr)
        #expect(root["status"] as? String == "available")
        #expect(root["dataOnly"] as? Bool == true)
        #expect(root["shotId"] as? String == "lever-shot-1")

        let columns = try #require(root["columns"] as? [String])
        #expect(columns == [
            "elapsedMs",
            "pressureBar",
            "machineFlowMlPerSecond",
            "waterMl",
            "temperatureC",
            "scaleWeightGrams",
            "estimatedScaleFlowGramsPerSecond",
            "brewing",
            "statusBits",
            "beverageWeightGrams",
            "beverageWeightSource",
            "beverageSegmentId",
        ])
        let rows = try #require(root["rows"] as? [[Any]])
        #expect(rows.count == 5)
        for row in rows {
            #expect(row.count == 12) // Strictly 12 columns even though v5 carries leverOpeningPercent!
        }
        // Compensated temperature (94.00 - 1.00 = 93.0)
        #expect((rows[0][4] as? NSNumber)?.doubleValue == 93.0)
        #expect(rows[1][10] as? String == "CONFIRMED")

        // Unauthorized / out-of-scope shotId is rejected
        let scopedOut = ExtractionSamplesProjection.read(
            shotId: "lever-shot-1",
            offset: 0,
            limit: 10,
            observations: { observations },
            loadSamples: { _ in loaded },
            selectedHistoryId: "other-shot-99"
        )
        #expect((try parseJSONObject(scopedOut))["status"] as? String == "not_found")

        let unauthorized = ExtractionSamplesProjection.read(
            shotId: "unknown-shot-42",
            offset: 0,
            limit: 10,
            observations: { observations },
            loadSamples: { _ in loaded }
        )
        #expect((try parseJSONObject(unauthorized))["status"] as? String == "not_found")

        // authorizedShotId grants explicit access to that single shot
        let authorized = ExtractionSamplesProjection.read(
            shotId: "explicit-shot-7",
            offset: 0,
            limit: 10,
            observations: { [] },
            loadSamples: { id in id == "explicit-shot-7" ? loaded : [] },
            authorizedShotId: "explicit-shot-7"
        )
        #expect((try parseJSONObject(authorized))["status"] as? String == "available")

        // Dynamic row-aligned truncation strictly <= 32,000 chars for 500 dense points
        let densePoints: [ShotPoint] = (0..<500).map { (idx: Int) -> ShotPoint in
            let elapsedMs = Int64(idx) * 200
            let water = 100 + idx
            let weight = 12345 + idx
            let beverage = 11234 + idx
            return ShotPoint(
                elapsedMs: elapsedMs,
                pressureTenthsBar: 95,
                machineFlowTenthsMlPerSecond: 25,
                waterTenthsMl: water,
                temperatureHundredthsC: 9325,
                weightHundredthsGram: weight,
                scaleFlowHundredths: 234,
                brewing: true,
                statusBits: 0x40,
                beverageHundredthsGram: beverage,
                beverageSource: .estimated,
                beverageSegmentId: 12,
                brewCompensationTenthsC: 15,
                leverOpeningPercent: 77
            )
        }
        let paged = ExtractionSamplesProjection.page(shotId: "dense-500", points: densePoints, offset: 0, limit: 500)
        #expect(paged.utf16.count <= ExtractionSamplesProjection.maxOutputChars)
        let pagedRoot = try parseJSONObject(paged)
        let pagedRows = try #require(pagedRoot["rows"] as? [[Any]])
        #expect(pagedRows.count > 0 && pagedRows.count < 500)
        #expect(pagedRows.allSatisfy { $0.count == 12 })
        #expect(pagedRoot["truncated"] as? Bool == true)
        #expect((pagedRoot["nextOffset"] as? NSNumber)?.intValue == pagedRows.count)
    }

    // MARK: - 2. DomainReadOnlyQuery (Curves, Beans v3, Sequences, History, Status & MachineContext)

    @Test("domainReadOnlyQueryProjectsDataOnlySnapshotsForCurvesBeansSequencesAndHistory")
    func domainReadOnlyQueryProjectsDataOnlySnapshotsForCurvesBeansSequencesAndHistory() async throws {
        let curve = sampleEditableCurve()
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        let factory1 = try #require(factoryCatalog.curve(id: "factory-v3-001"))

        let curvesJSON = DomainReadOnlyQuery.curves(
            rows: [DomainReadOnlyQuery.fromDocument(curve), DomainReadOnlyQuery.fromFactory(factory1)],
            query: "",
            offset: 0,
            limit: 10
        )
        let curvesRoot = try parseJSONObject(curvesJSON)
        #expect(curvesRoot["status"] as? String == "available")
        #expect(curvesRoot["dataOnly"] as? Bool == true)
        #expect((curvesRoot["items"] as? [[String: Any]])?.count == 2)

        // Factory curve detail returns readOnly copyTemplate without "id" + sourceFingerprint
        let factoryDetailJSON = DomainReadOnlyQuery.factoryCurveDocument(id: factory1.id, factoryCurve: factory1)
        let factoryDetail = try parseJSONObject(factoryDetailJSON)
        #expect(factoryDetail["origin"] as? String == "factory")
        #expect(factoryDetail["readOnly"] as? Bool == true)
        #expect(factoryDetail["dataOnly"] as? Bool == true)
        let template = try #require(factoryDetail["copyTemplate"] as? [String: Any])
        #expect(template["id"] == nil)
        #expect((factoryDetail["sourceFingerprint"] as? String)?.count == 64)

        // Bean projection: pinned first, default hides empty/frozen/done/transit, truncates long notes in list but full in detail
        let b1 = BatchBalance(batch: BeanBatch(id: "b1", bean: Bean(id: "bean1", name: "Standard"), initialMg: 250_000, roastedOnEpochDay: 20_000), balanceMg: 200_000)
        let b2 = BatchBalance(batch: BeanBatch(id: "b2", bean: Bean(id: "bean2", name: "Pinned Gesha"), initialMg: 250_000, roastedOnEpochDay: 20_000), balanceMg: 150_000)
        let b3Frozen = BatchBalance(batch: BeanBatch(id: "b3", bean: Bean(id: "bean3", name: "Frozen Bean"), initialMg: 250_000), balanceMg: 250_000)
        let longNotes = String(repeating: "花香甜感", count: 50) // 200 chars > 120
        let metaMap: [String: BeanMetadata] = [
            "bean2": BeanMetadata(flavorNotes: "茉莉 · 柑橘", roaster: "TestRoaster", restDays: 5, peakDays: 30, brewNotes: longNotes, pinned: true),
        ]
        let batchMetaMap: [String: BatchMetadata] = [
            "b2": BatchMetadata(priceCents: 12_800, currency: "CNY"),
            "b3": BatchMetadata(archived: true, storageStatus: BeanMetadataStore.statusFrozen),
        ]
        let beansJSON = DomainReadOnlyQuery.beans(
            batches: [b1, b2, b3Frozen],
            beanMetadata: metaMap,
            batchMetadata: batchMetaMap,
            preparation: nil,
            query: "",
            includeEmpty: false,
            storageStatus: nil,
            offset: 0,
            limit: 10,
            todayEpochDay: 20_010
        )
        let beansRoot = try parseJSONObject(beansJSON)
        #expect(beansRoot["dataOnly"] as? Bool == true)
        let beanItems = try #require(beansRoot["items"] as? [[String: Any]])
        #expect(beanItems.count == 2) // b3Frozen hidden by default
        #expect(beanItems[0]["batchId"] as? String == "b2") // Pinned first
        #expect(beanItems[0]["brewNotesTruncated"] as? Bool == true)
        #expect(beanItems[0]["phase"] != nil)
        #expect(beanItems[0]["cost"] != nil)

        let detailJSON = DomainReadOnlyQuery.beanDetail(
            batchId: "b2",
            batches: [b1, b2, b3Frozen],
            beanMetadata: metaMap,
            batchMetadata: batchMetaMap,
            preparation: nil,
            todayEpochDay: 20_010
        )
        let detailRoot = try parseJSONObject(detailJSON)
        let detailBean = try #require(detailRoot["bean"] as? [String: Any])
        #expect(detailBean["brewNotes"] as? String == longNotes)
        #expect(detailBean["brewNotesTruncated"] == nil)

        // Sequence projection flags > 2.0 bar channeling risk
        let highPressureSeq = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "High Pressure Split",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: .init(steps: [
                .init(stepName: "Step 1", curve: curve, repeatCount: 2, restAfterSeconds: 10),
            ], groupRepeatCount: 1)
        )
        let seqJSON = DomainReadOnlyQuery.sequences(rows: [highPressureSeq], query: "", mode: nil, offset: 0, limit: 10)
        let seqItems = try #require((try parseJSONObject(seqJSON))["items"] as? [[String: Any]])
        #expect(seqItems.count == 1)
        #expect(seqItems[0]["hasHighPressureChannelingRisk"] as? Bool == true)
        #expect((seqItems[0]["maxPressureBar"] as? NSNumber)?.doubleValue == 9.0)

        // History separates observedDurationSeconds vs preInterruptionMachineElapsedSeconds
        let interruptedObs = BrewJournalObservation(
            id: "shot-int",
            curveId: "factory-v3-001",
            startedAtMs: 1_740_000_100_000,
            endedAtMs: nil,
            elapsedMs: nil,
            status: .unknown,
            observedMachineElapsedSeconds: 14,
            timingEvidenceVersion: 1,
            machineTimingInterrupted: true
        )
        let histJSON = DomainReadOnlyQuery.extractionHistory(
            entries: [BrewJournalEntry(observation: interruptedObs, notes: BrewJournalNotes())],
            curveId: nil,
            beanId: nil,
            beanQuery: nil,
            offset: 0,
            limit: 10
        )
        let histItems = try #require((try parseJSONObject(histJSON))["items"] as? [[String: Any]])
        #expect(histItems.count == 1)
        #expect(histItems[0]["observedDurationSeconds"] is NSNull)
        #expect((histItems[0]["preInterruptionMachineElapsedSeconds"] as? NSNumber)?.intValue == 14)
    }

    @Test("m5gShotHistoryReconciliationAndAuthoritativeExtractionMetadata")
    func m5gShotHistoryReconciliationAndAuthoritativeExtractionMetadata() async throws {
        let dir = try makeTempDir(prefix: "m5g-reconcile")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let journal = try BrewJournalStore(sandbox: sandbox)

        // Existing noted shot in BrewJournalStore (started as non-terminal running)
        let notedObs = BrewJournalObservation(
            id: "shot-noted",
            curveId: "factory-v3-012",
            startedAtMs: 1_740_000_200_000,
            status: .running,
            slot: 2
        )
        try await journal.observe(notedObs)
        var userNotes = BrewJournalNotes()
        userNotes.taste = "甜感明显"
        userNotes.rating = 5
        try await journal.editUserNotes(id: "shot-noted", notes: userNotes)

        // ShotHistoryStore holds:
        // 1) completed version of shot-noted (should upgrade observation while preserving user notes)
        // 2) legacy shot-unreconciled missing from BrewJournalStore (with out-of-range legacy coverage to verify safe clamping)
        // 3) .notStarted rejected shot (must be excluded)
        let historyEntries: [ShotHistoryEntry] = [
            ShotHistoryEntry(
                id: "shot-noted",
                curveId: "factory-v3-012",
                startedAtMs: 1_740_000_200_000,
                endedAtMs: 1_740_000_232_200,
                elapsedMs: 32_200,
                status: .ended,
                reason: "TARGET_WEIGHT",
                weightHundredthsGram: 3_620,
                slot: 2,
                observedRunning: true,
                observedMachineElapsedSeconds: 32,
                timingEvidenceVersion: 1,
                observedSampleCoverageMs: 32_000,
                machineTimingInterrupted: false
            ),
            ShotHistoryEntry(
                id: "shot-unreconciled",
                curveId: "factory-v3-012",
                startedAtMs: 1_740_000_100_000,
                endedAtMs: 1_740_000_132_200,
                elapsedMs: 32_200,
                status: .ended,
                reason: "MANUAL",
                weightHundredthsGram: 3_760,
                slot: 7,
                observedRunning: true,
                observedMachineElapsedSeconds: 32,
                timingEvidenceVersion: 1,
                observedSampleCoverageMs: 0,
                machineTimingInterrupted: false
            ),
            ShotHistoryEntry(
                id: "shot-not-started",
                curveId: "factory-v3-001",
                startedAtMs: 1_740_000_300_000,
                status: .notStarted,
                reason: "Extraction start rejected by safety gate"
            ),
        ]

        // 1. Read-only merge includes both shots, preserves notes, excludes .notStarted
        let merged = BrewJournalStore.mergedWithShotHistory(
            journalEntries: await journal.entries(),
            historyEntries: historyEntries
        )
        #expect(merged.count == 2)
        #expect(merged.map(\.observation.id) == ["shot-noted", "shot-unreconciled"])
        #expect(merged[0].observation.status == .ended)
        #expect(merged[0].observation.reason == "TARGET_WEIGHT")
        #expect(merged[0].notes.taste == "甜感明显")
        #expect(merged[0].notes.rating == 5)
        #expect(merged[1].observation.observedSampleCoverageMs == nil)

        // 2. reconcileRecent persists unreconciled shot without losing notes
        let nonNotStarted = historyEntries
            .filter { $0.status != .notStarted }
            .map(BrewJournalObservation.init(shotHistoryEntry:))
        let changed = try await journal.reconcileRecent(nonNotStarted)
        #expect(changed == true)
        let persisted = await journal.entries()
        #expect(persisted.count == 2)
        let persistedNoted = try #require(persisted.first(where: { $0.observation.id == "shot-noted" }))
        #expect(persistedNoted.notes.taste == "甜感明显")
        #expect(persistedNoted.observation.status == .ended)

        // 3. DomainReadOnlyQuery.extractionHistory exposes curveName, slot, slotLabel, stopReason, endedAtEpochMs, elapsedMs
        let json = DomainReadOnlyQuery.extractionHistory(
            entries: merged,
            limit: 10,
            curveDisplayNames: ["factory-v3-012": "中烘 Slayer 式定量"]
        )
        let items = try #require((try parseJSONObject(json))["items"] as? [[String: Any]])
        #expect(items.count == 2)

        #expect(items[0]["shotId"] as? String == "shot-noted")
        #expect(items[0]["status"] as? String == "ENDED")
        #expect(items[0]["stopReason"] as? String == "TARGET_WEIGHT")
        #expect(items[0]["curveId"] as? String == "factory-v3-012")
        #expect(items[0]["curveName"] as? String == "中烘 Slayer 式定量")
        #expect((items[0]["slot"] as? NSNumber)?.intValue == 2)
        #expect(items[0]["slotLabel"] as? String == "B")
        #expect((items[0]["endedAtEpochMs"] as? NSNumber)?.int64Value == 1_740_000_232_200)
        #expect((items[0]["elapsedMs"] as? NSNumber)?.int64Value == 32_200)

        #expect(items[1]["shotId"] as? String == "shot-unreconciled")
        #expect(items[1]["stopReason"] as? String == "MANUAL")
        #expect((items[1]["slot"] as? NSNumber)?.intValue == 7)
        #expect(items[1]["slotLabel"] as? String == "app_custom")
    }

    // MARK: - 3. DomainCurveProposalValidator (Anti-ABA Revision, Dual-Scale StartPolicy, Screenshot Transcription & Duplicate Keys)

    @Test("curveProposalValidatorEnforcesRevisionAntiABAScreenshotDuplicateKeysAndStartPolicy")
    func curveProposalValidatorEnforcesRevisionAntiABAScreenshotDuplicateKeysAndStartPolicy() async throws {
        let dir = try makeTempDir(prefix: "m5a-curve-val")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let store = try CustomCurveStore(sandbox: sandbox)

        let existing = sampleEditableCurve(name: "Original")
        try await store.save(existing)

        // 1. Replace proposal binds current revision R; mutating store to R+1 rejects stale save (anti-ABA)
        var modifiedJSON = try JSONSerialization.jsonObject(with: Data(sampleEditableCurve(name: "Updated").encode().utf8)) as! [String: Any]
        modifiedJSON.removeValue(forKey: "id")
        let replaceArgsData = try JSONSerialization.data(withJSONObject: [
            "operation": "replace",
            "targetId": existing.id,
            "curve": modifiedJSON,
        ])
        let replaceArgs = String(decoding: replaceArgsData, as: UTF8.self)
        let proposal = try await DomainCurveProposalValidator.validate(argumentsJSON: replaceArgs, store: store)
        #expect(proposal.operation == .replace)
        #expect(proposal.expectedRevision == 1)

        // Concurrent user edit bumps revision 1 -> 2 -> 3 (even restoring original content = ABA!)
        try await store.save(sampleEditableCurve(name: "User Temp"))
        try await store.save(existing)
        #expect(await store.revision == 3)

        await #expect(throws: CustomCurveStoreError.self) {
            _ = try await DomainCurveProposalValidator.verifyAndSave(
                proposal: proposal,
                edited: proposal.after,
                store: store
            )
        }

        // 2. Screenshot transcription: deterministic schema-3 mapping + duplicate key rejection + untrusted attachment rejection
        let validScreenshot = """
        {
          "operation": "transcribe_screenshot",
          "transcription": {
            "sourceAttachmentId": "img-trusted-1",
            "name": "HOYI Flow Shot",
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
        let transcribed = try await DomainCurveProposalValidator.validate(
            argumentsJSON: validScreenshot,
            store: store,
            availableImageIds: ["img-trusted-1"]
        )
        #expect(transcribed.operation == .transcribeScreenshot)
        #expect(transcribed.after.controlMode == .flow)
        #expect(transcribed.after.configuration?.variableFlowLogic == true)
        #expect(transcribed.after.configuration?.pressureLogic == false)
        #expect(transcribed.after.configuration?.firstSegmentFlowMode == false)
        #expect(transcribed.after.configuration?.inactiveStages.count == 2)
        #expect(transcribed.after.targetHundredthsGram == 3600)
        #expect(transcribed.after.configuration?.compensationHundredthsGram == 50)

        // Untrusted attachment ID rejected
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainCurveProposalValidator.validate(
                argumentsJSON: validScreenshot,
                store: store,
                availableImageIds: ["other-img"]
            )
        }

        // Disguised duplicate "operation" key rejected
        let disguisedDuplicate = """
        {
          "operation": "transcribe_screenshot",
          "operation": "create",
          "curve": {}
        }
        """
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainCurveProposalValidator.validate(
                argumentsJSON: disguisedDuplicate,
                store: store,
                availableImageIds: ["img-trusted-1"]
            )
        }
    }

    // MARK: - 4. DomainActionProposalValidator & DomainEditorDraftTokens (25-Field Baseline, defaultCurveId, Sequence Risk, invalidateAll)

    @Test("actionProposalValidatorAndDraftTokensEnforceAntiABAAndInvalidateAllForBackupRestore")
    func actionProposalValidatorAndDraftTokensEnforceAntiABAAndInvalidateAllForBackupRestore() async throws {
        let dir = try makeTempDir(prefix: "m5a-action-val")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let metadata = try BeanMetadataStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let curveStore = try CustomCurveStore(sandbox: sandbox)
        let seqStore = try CurveSequenceStore(sandbox: sandbox)
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        let library = CurveLibrary(factoryCatalog: factoryCatalog, customCurveStore: curveStore, sequenceStore: seqStore)

        let batch = BeanBatch(id: "batch-1", bean: Bean(id: "bean-1", name: "Kenya AA"), initialMg: 250_000)
        _ = try await inventory.addBatch(eventId: "add-1", batch: batch)
        try await metadata.setFlavor(beanId: "bean-1", rawFlavor: "黑醋栗")

        // 1. Bean proposal rejects empty-string defaultCurveId and unknown curveId, accepts real factory-v3-001
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainActionProposalValidator.validateBean(
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-1","defaultCurveId":""}"#,
                inventory: inventory,
                metadata: metadata,
                library: library
            )
        }
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainActionProposalValidator.validateBean(
                argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-1","defaultCurveId":"draft-99999999-9999-4999-8999-999999999999"}"#,
                inventory: inventory,
                metadata: metadata,
                library: library
            )
        }
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainActionProposalValidator.validateBean(
                argumentsJSON: #"{"operation":"create_bean_batch","beanName":"Conflict","initialGrams":200,"priceYuan":100,"priceCents":9900}"#,
                inventory: inventory,
                metadata: metadata,
                library: library
            )
        }

        let beanProposal = try await DomainActionProposalValidator.validateBean(
            argumentsJSON: #"{"operation":"edit_bean_batch","batchId":"batch-1","roaster":"Seesaw","defaultCurveId":"factory-v3-001"}"#,
            inventory: inventory,
            metadata: metadata,
            library: library
        )
        #expect(beanProposal.operation == "edit_bean_batch")
        #expect(beanProposal.roaster == "Seesaw")
        #expect(beanProposal.defaultCurveId == "factory-v3-001")
        #expect(beanProposal.editBaseline?.beanName == "Kenya AA")
        #expect(beanProposal.editBaseline?.flavorNotes == "黑醋栗")

        // Roundtrip DomainActionCard with SHA-256 fingerprint
        let beanCard = try DomainActionCard.bean(beanProposal)
        let decodedCard = try DomainActionCard.decode(beanCard.encode())
        #expect(decodedCard == beanCard)
        #expect(try decodedCard.beanProposal() == beanProposal)

        // 2. Draft token anti-ABA on 25-field BeanEditSnapshot
        let tokens = DomainEditorDraftTokens()
        let beanToken = try await tokens.putBean(
            proposal: beanProposal,
            beanExists: { id in await inventory.batches().contains { $0.batch.bean.id == id } },
            originCurrent: { true },
            currentFlavor: { id in await metadata.flavorOf(id) },
            currentEditSnapshot: { bId in
                guard let bb = await inventory.batch(id: bId) else { return nil }
                return DomainBeanEditSnapshot.from(
                    batch: bb.batch,
                    beanMeta: await metadata.metadataOf(bb.batch.bean.id),
                    batchMeta: await metadata.batchMetadataOf(bId)
                )
            }
        )
        #expect(await tokens.isBeanAvailable(token: beanToken) == true)

        // Mutating bean metadata invalidates the bean draft token (anti-ABA!)
        try await metadata.setFlavor(beanId: "bean-1", rawFlavor: "蓝莓")
        #expect(await tokens.isBeanAvailable(token: beanToken) == false)

        // 3. Sequence proposal flags >2.0 bar risk & revision anti-ABA
        let curve = sampleEditableCurve()
        let seqArgsData = try JSONSerialization.data(withJSONObject: [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "High-P Sequence",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": NSNull(),
                        "stepName": "HighP",
                        "curve": try JSONSerialization.jsonObject(with: Data(curve.encode().utf8)),
                        "repeatCount": 2,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ],
        ])
        let seqProposal = try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: String(decoding: seqArgsData, as: UTF8.self),
            store: seqStore
        )
        #expect(seqProposal.hasHighPressureChannelingRisk == true)
        let seqToken = try await tokens.putSequence(proposal: seqProposal, store: seqStore, originCurrent: { true })

        // 4. Curve & Review draft tokens + invalidateAll() before backup restore clears ALL tokens across all 4 domains
        let curveCreateData = try JSONSerialization.data(withJSONObject: [
            "operation": "create",
            "curve": {
                var obj = try! JSONSerialization.jsonObject(with: Data(curve.encode().utf8)) as! [String: Any]
                obj.removeValue(forKey: "id")
                return obj
            }(),
        ])
        let curveProposal = try await DomainCurveProposalValidator.validate(
            argumentsJSON: String(decoding: curveCreateData, as: UTF8.self),
            store: curveStore
        )
        let curveToken = try await tokens.putCurve(proposal: curveProposal, store: curveStore, originCurrent: { true })

        try await journal.observe(
            BrewJournalObservation(id: "shot-rev-1", curveId: "factory-v3-001", startedAtMs: 1_740_000_050_000, status: .ended)
        )
        let reviewProposal = try await DomainActionProposalValidator.validateReview(
            argumentsJSON: #"{"shotId":"shot-rev-1","rating":5,"taste":"甜感饱满"}"#,
            journal: journal,
            findBean: { _ in nil }
        )
        let reviewToken = try await tokens.putReview(proposal: reviewProposal, journal: journal, originCurrent: { true })

        #expect(await tokens.isCurveAvailable(token: curveToken) == true)
        #expect(await tokens.isSequenceAvailable(token: seqToken) == true)
        #expect(await tokens.isReviewAvailable(token: reviewToken) == true)

        // Backup restore safety hook: invalidateAll() wipes every pending draft token immediately
        await tokens.invalidateAll()
        #expect(await tokens.isCurveAvailable(token: curveToken) == false)
        #expect(await tokens.isSequenceAvailable(token: seqToken) == false)
        #expect(await tokens.isReviewAvailable(token: reviewToken) == false)
        #expect(await tokens.curveProposal(for: curveToken) == nil)
        #expect(await tokens.sequenceProposal(for: seqToken) == nil)
        #expect(await tokens.reviewProposal(for: reviewToken) == nil)
    }

    // MARK: - 5. ShotReviewAttemptsStore (Atomic F_FULLFSYNC, Passthrough Validation, 500-Entry Cap, Fail-Closed Corruption, Reload)

    @Test("shotReviewAttemptsStoreRoundtripsAllStatusesPassesPassthroughValidationAndFailsClosedOnCorruption")
    func shotReviewAttemptsStoreRoundtripsAllStatusesPassesPassthroughValidationAndFailsClosedOnCorruption() async throws {
        let dir = try makeTempDir(prefix: "m5a-review-store")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let store = ShotReviewAttemptsStore(sandbox: sandbox)
        let fileURL = sandbox.filesDirectory.appendingPathComponent(ShotReviewAttemptsStore.fileName)

        // Strict 3-slot validation (1..115 each, single line, joined <= 360)
        let formatted = try ShotReviewAttemptsStore.validateThreeSlotReview(
            good: "亮点：前段升压稳定",
            deviation: "偏差：尾段流速略偏快",
            nextCup: "下一杯：研磨度调细半格"
        )
        #expect(throws: ShotReviewAttemptsError.self) {
            _ = try ShotReviewAttemptsStore.validateThreeSlotReview(good: "多行\n非法", deviation: "b", nextCup: "c")
        }
        #expect(throws: ShotReviewAttemptsError.self) {
            _ = try ShotReviewAttemptsStore.validateThreeSlotReview(good: String(repeating: "a", count: 116), deviation: "b", nextCup: "c")
        }

        await store.publishRetained(["s-ready", "s-failed", "s-unknown", "s-pending"])

        // Unretained shot cannot be reserved
        #expect(await store.reserve(shotId: "s-unretained") == false)

        // Reserve & finish all 4 statuses
        #expect(await store.reserve(shotId: "s-ready") == true)
        #expect(await store.reserve(shotId: "s-ready") == false) // idempotent no-double-reserve
        try await store.finish(shotId: "s-ready", result: ShotReviewResult(status: .ready, text: formatted))

        #expect(await store.reserve(shotId: "s-failed") == true)
        try await store.finish(shotId: "s-failed", result: ShotReviewResult(status: .failed))

        #expect(await store.reserve(shotId: "s-unknown") == true)
        try await store.finish(shotId: "s-unknown", result: ShotReviewResult(status: .unknown))

        #expect(await store.reserve(shotId: "s-pending") == true)

        // Disk file MUST pass PassthroughDocumentValidator.validateShotReviewAttempts!
        let diskBytes = try Data(contentsOf: fileURL)
        try PassthroughDocumentValidator.validateShotReviewAttempts(diskBytes)

        // Reload from fresh store instance verifies roundtrip
        let reloaded = ShotReviewAttemptsStore(sandbox: sandbox)
        #expect(await reloaded.read(shotId: "s-ready") == ShotReviewResult(status: .ready, text: formatted))
        #expect(await reloaded.read(shotId: "s-failed") == ShotReviewResult(status: .failed))
        #expect(await reloaded.read(shotId: "s-unknown") == ShotReviewResult(status: .unknown))
        #expect(await reloaded.read(shotId: "s-pending") == ShotReviewResult(status: .pending))

        // Pruning drops non-retained entries cleanly
        await reloaded.publishRetained(["s-ready"])
        #expect(await reloaded.prune() == true)
        #expect(await reloaded.read(shotId: "s-ready") != nil)
        #expect(await reloaded.read(shotId: "s-failed") == nil)

        // Retention cap: publishRetained ignores > 500 IDs
        let overCap = Set((0...500).map { "shot-\($0)" })
        await reloaded.publishRetained(overCap)
        #expect(await reloaded.reserve(shotId: "shot-0") == false)

        // Fail-closed on corruption: refuses to overwrite corrupted disk bytes!
        let corruptDir = try makeTempDir(prefix: "m5a-review-corrupt")
        defer { try? FileManager.default.removeItem(at: corruptDir) }
        let corruptSandbox = try makeSandbox(base: corruptDir)
        let corruptURL = corruptSandbox.filesDirectory.appendingPathComponent(ShotReviewAttemptsStore.fileName)
        let corruptBytes = Data(#"{"s1":{"status":"READY"}}"#.utf8) // READY missing required text!
        try corruptBytes.write(to: corruptURL)

        let corruptStore = ShotReviewAttemptsStore(sandbox: corruptSandbox)
        await corruptStore.publishRetained(["s2"])
        #expect(await corruptStore.isCorrupted == true)
        #expect(await corruptStore.reserve(shotId: "s2") == false)
        #expect(await corruptStore.prune() == false)
        await #expect(throws: ShotReviewAttemptsError.self) {
            _ = try await corruptStore.allEntries()
        }
        // Original corrupted bytes MUST remain untouched on disk!
        #expect(try Data(contentsOf: corruptURL) == corruptBytes)

        // After external restore fixes disk bytes, reloadFromDisk() recovers cleanly
        let validBytes = Data(#"{"s-restored":{"status":"READY","text":"亮点：好\n偏差：无\n下一杯：保持"}}"#.utf8)
        try validBytes.write(to: corruptURL)
        await corruptStore.reloadFromDisk()
        #expect(await corruptStore.isCorrupted == false)
        #expect(await corruptStore.read(shotId: "s-restored")?.status == .ready)
    }

    // MARK: - 6. Live Status & MachineContext Read-Only Snapshots

    @Test("domainReadOnlyQueryProjectsFreshAndStaleStatusAndMachineContext")
    func domainReadOnlyQueryProjectsFreshAndStaleStatusAndMachineContext() throws {
        // Fresh telemetry surfaces metrics + alarm mask; stale hides live readings
        let freshMachine = DomainReadOnlyQuery.MachineStatusSnapshot(
            connectionStatus: "connected",
            connectionState: "CONNECTED",
            telemetryAgeMs: 120,
            telemetryFresh: true,
            observedMode: "idle",
            brewing: false,
            sleepState: "awake",
            asleep: false,
            brewTemperatureC: 93.2,
            brewPressureBar: 0.0,
            steamTemperatureC: 132.5,
            steamPressureBar: 1.4,
            machineFlowMlPerSecond: 0.0,
            waterMl: 0.0,
            machineElapsedSeconds: 0,
            activeAlarmBits: 0x0001
        )
        let staleScale = DomainReadOnlyQuery.ScaleStatusSnapshot(
            connectionStatus: "disconnected",
            connectionState: "DISCONNECTED",
            telemetryAgeMs: 9_000,
            telemetryFresh: false,
            weightGrams: 42.5,
            flowGramsPerSecond: 1.8,
            batteryPercent: 80
        )
        let statusRoot = try parseJSONObject(
            DomainReadOnlyQuery.currentStatus(machine: freshMachine, scale: staleScale, capturedAtEpochMs: 1_740_000_000_000)
        )
        #expect(statusRoot["status"] as? String == "available")
        #expect(statusRoot["dataOnly"] as? Bool == true)
        let mObj = try #require(statusRoot["machine"] as? [String: Any])
        #expect((mObj["brewTemperatureC"] as? NSNumber)?.doubleValue == 93.2)
        #expect((mObj["activeAlarmBits"] as? NSNumber)?.intValue == 1)
        let sObj = try #require(statusRoot["scale"] as? [String: Any])
        #expect(sObj["weightGrams"] is NSNull) // Stale scale readings suppressed!
        #expect(sObj["batteryPercent"] is NSNull)

        // MachineContext surfaces firmware, leverMode, compensation, and weekly sleep
        let settings = CoffeeSettings(
            firmwareMajor: 1,
            firmwareMinor: 1,
            firmwarePatch: 6,
            flags: 0xC0, // pressure + flow lever mode
            brewTemperatureC: 93,
            brewCompensationTenthsC: 12,
            steamTemperatureC: 135,
            standbyMinutes: 30,
            standbyTemperatureC: 70,
            cupCount: 512,
            filterFlags: 0x01,
            raw: ByteFrame([0x83])
        )
        let weekly = try WeeklySleepSchedule(days: (0..<7).map { idx in
            WeeklySleepDay(
                enabled: idx < 5,
                time: SleepDay(sleepHour: 22, sleepMinute: 0, wakeHour: 7, wakeMinute: 30)
            )
        })
        let ctxRoot = try parseJSONObject(
            DomainReadOnlyQuery.machineContext(
                DomainReadOnlyQuery.MachineContextSnapshot(
                    serviceBound: true,
                    connectionStatus: "connected",
                    connectionState: "CONNECTED",
                    settings: settings,
                    settingsAgeMs: 250,
                    weeklySleep: weekly,
                    alarmBits: 0x0000
                ),
                capturedAtEpochMs: 1_740_000_000_000
            )
        )
        let settingsOut = try #require(ctxRoot["settings"] as? [String: Any])
        #expect(settingsOut["firmware"] as? String == "1.1.6")
        #expect(settingsOut["leverMode"] as? String == "pressure_and_flow")
        #expect((settingsOut["brewCompensationC"] as? NSNumber)?.doubleValue == 1.2)
        let sleepOut = try #require(ctxRoot["weeklySleepSchedule"] as? [String: Any])
        #expect((sleepOut["days"] as? [[String: Any]])?.count == 7)
    }

    // MARK: - 7. Curve Copy From Factory, Card Fingerprint Integrity & Screenshot Decimal Precision

    @Test("curveProposalValidatorSupportsFactoryCopyCardFingerprintTamperDetectionAndDecimalPrecision")
    func curveProposalValidatorSupportsFactoryCopyCardFingerprintTamperDetectionAndDecimalPrecision() async throws {
        let dir = try makeTempDir(prefix: "m5a-curve-card")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)
        let store = try CustomCurveStore(sandbox: sandbox)
        let catalog = try BundledFactoryCurveCatalog.loadBundled()
        let factory = try #require(catalog.curve(id: "factory-v3-001"))

        // copy_from_factory produces valid proposal with 64-hex sourceFingerprint
        var copyCurveObj = try JSONSerialization.jsonObject(
            with: Data(sampleEditableCurve(name: "Factory Derived").encode().utf8)
        ) as! [String: Any]
        copyCurveObj.removeValue(forKey: "id")
        let copyArgsData = try JSONSerialization.data(withJSONObject: [
            "operation": "copy_from_factory",
            "sourceId": factory.id,
            "curve": copyCurveObj,
        ])
        let copyProposal = try await DomainCurveProposalValidator.validate(
            argumentsJSON: String(decoding: copyArgsData, as: UTF8.self),
            store: store,
            resolveFactory: { id in catalog.curve(id: id) }
        )
        #expect(copyProposal.operation == .copyFromFactory)
        #expect(copyProposal.factorySourceId == factory.id)
        #expect(copyProposal.factorySourceFingerprint?.count == 64)

        // DomainActionCard roundtrip + tamper detection on sequence proposal
        let seqStore = try CurveSequenceStore(sandbox: sandbox)
        let seqPayloadData = try JSONSerialization.data(withJSONObject: [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Tamper Check Sequence",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": NSNull(),
                        "stepName": "Step 1",
                        "curve": try JSONSerialization.jsonObject(with: Data(copyProposal.after.encode().utf8)),
                        "repeatCount": 2,
                        "restAfterSeconds": 10,
                    ]],
                ],
            ],
        ])
        let seqProp = try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: String(decoding: seqPayloadData, as: UTF8.self),
            store: seqStore
        )
        let card = try DomainActionCard.sequence(seqProp)
        let encodedCard = try card.encode()
        let decodedCard = try DomainActionCard.decode(encodedCard)
        #expect(decodedCard == card)
        #expect(try decodedCard.sequenceProposal()?.after == seqProp.after)

        // Tampering card payload breaks SHA-256 fingerprint verification
        let tampered = encodedCard.replacingOccurrences(of: "Tamper Check Sequence", with: "Tampered Name")
        #expect(throws: DomainProposalValidationError.self) {
            _ = try DomainActionCard.decode(tampered)
        }

        // Screenshot transcription handles tricky decimal literals (-0.3, 2.3, 36.4) cleanly without FP drift
        let decimalScreenshot = """
        {
          "operation": "transcribe_screenshot",
          "transcription": {
            "sourceAttachmentId": "img-fp-1",
            "name": "Decimal Precision",
            "mode": "pressure",
            "logic": "follow",
            "firstStageUnit": "bar",
            "temperatureC": 92,
            "totalWaterMl": 45,
            "targetWeightG": 36.4,
            "compensationG": -0.3,
            "preinfusionSeconds": 3,
            "firstDurationSeconds": 5,
            "stages": [
              {"target": 2.3, "unit": "bar", "waterMl": 15},
              {"target": 8.7, "unit": "bar", "waterMl": 30}
            ]
          }
        }
        """
        let decimalProposal = try await DomainCurveProposalValidator.validate(
            argumentsJSON: decimalScreenshot,
            store: store,
            availableImageIds: ["img-fp-1"]
        )
        #expect(decimalProposal.after.targetHundredthsGram == 3640)
        #expect(decimalProposal.after.configuration?.compensationHundredthsGram == -30)
        #expect(decimalProposal.after.stages[0].target == 23)
        #expect(decimalProposal.after.stages[1].target == 87)
    }

    // MARK: - 8. End-to-End One-Shot Draft Token Commits & Async Sample Projection Security

    @Test("draftTokensPersistOneShotAndRejectReplayAcrossAllFourDomains")
    func draftTokensPersistOneShotAndRejectReplayAcrossAllFourDomains() async throws {
        let dir = try makeTempDir(prefix: "m5a-oneshot")
        defer { try? FileManager.default.removeItem(at: dir) }
        let sandbox = try makeSandbox(base: dir)

        let curveStore = try CustomCurveStore(sandbox: sandbox)
        let seqStore = try CurveSequenceStore(sandbox: sandbox)
        let inventory = try BeanInventoryStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let metadata = try BeanMetadataStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let journal = try BrewJournalStore(sandbox: sandbox, clock: { 1_740_000_000_000 })
        let shotStore = try ShotHistoryStore(sandbox: sandbox, nowMs: { 1_740_000_000_000 })
        let tokens = DomainEditorDraftTokens()

        // 1. Curve create -> saveCurve persists once and rejects replay
        var createCurveObj = try JSONSerialization.jsonObject(
            with: Data(sampleEditableCurve(name: "OneShot Curve").encode().utf8)
        ) as! [String: Any]
        createCurveObj.removeValue(forKey: "id")
        let curveArgs = try JSONSerialization.data(withJSONObject: ["operation": "create", "curve": createCurveObj])
        let curveProp = try await DomainCurveProposalValidator.validate(
            argumentsJSON: String(decoding: curveArgs, as: UTF8.self),
            store: curveStore
        )
        let cTok = try await tokens.putCurve(proposal: curveProp, store: curveStore)
        let savedCurve = try await tokens.saveCurve(token: cTok, edited: curveProp.after, store: curveStore)
        #expect(await curveStore.find(id: savedCurve.id)?.name == "OneShot Curve")
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await tokens.saveCurve(token: cTok, edited: curveProp.after, store: curveStore)
        }

        // 2. Sequence create -> saveSequence persists once and rejects replay
        let seqArgsData = try JSONSerialization.data(withJSONObject: [
            "operation": "create",
            "sequence": [
                "schema": 1,
                "kind": CurveSequenceDocument.kind,
                "name": "Gentle Pourover Seq",
                "targetHundredthsGram": 0,
                "mode": "custom-group",
                "customGroup": [
                    "groupRepeatCount": 1,
                    "steps": [[
                        "sourceCurveId": NSNull(),
                        "stepName": "Bloom",
                        "curve": try JSONSerialization.jsonObject(with: Data(sampleEditableCurve(name: "Bloom").encode().utf8)),
                        "repeatCount": 2,
                        "restAfterSeconds": 20,
                    ]],
                ],
            ],
        ])
        let seqProp = try await DomainActionProposalValidator.validateSequence(
            argumentsJSON: String(decoding: seqArgsData, as: UTF8.self),
            store: seqStore
        )
        let sTok = try await tokens.putSequence(proposal: seqProp, store: seqStore)
        let savedSeq = try await tokens.saveSequence(token: sTok, edited: seqProp.after, store: seqStore)
        #expect(await seqStore.find(id: savedSeq.id)?.name == "Gentle Pourover Seq")
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await tokens.saveSequence(token: sTok, edited: seqProp.after, store: seqStore)
        }

        // 3. Bean create_bean_batch -> commitBean executes once and rejects replay
        let factoryCatalog = try BundledFactoryCurveCatalog.loadBundled()
        let library = CurveLibrary(factoryCatalog: factoryCatalog, customCurveStore: curveStore, sequenceStore: seqStore)
        let beanProp = try await DomainActionProposalValidator.validateBean(
            argumentsJSON: #"{"operation":"create_bean_batch","beanName":"Sidamo Guji","initialGrams":250,"flavorNotes":"草莓 · 奶油"}"#,
            inventory: inventory,
            metadata: metadata,
            library: library
        )
        let bTok = try await tokens.putBean(proposal: beanProp, beanExists: { _ in false })
        let committedFirst = try await tokens.commitBean(token: bTok) {
            let newBatch = BeanBatch(id: "b-new", bean: Bean(id: "bean-new", name: beanProp.beanName), initialMg: beanProp.initialMg ?? 250_000)
            _ = try await inventory.addBatch(eventId: "add-new", batch: newBatch)
        }
        #expect(committedFirst == true)
        #expect(await inventory.batch(id: "b-new")?.batch.bean.name == "Sidamo Guji")
        let committedReplay = try await tokens.commitBean(token: bTok) {}
        #expect(committedReplay == false)

        // 4. Review -> rating strictly 1/3/5; saveReview updates journal once and rejects replay
        try await journal.observe(
            BrewJournalObservation(id: "shot-commit-1", curveId: "factory-v3-001", startedAtMs: 1_740_000_200_000, status: .ended)
        )
        await #expect(throws: DomainProposalValidationError.self) {
            _ = try await DomainActionProposalValidator.validateReview(
                argumentsJSON: #"{"shotId":"shot-commit-1","rating":4,"taste":"平衡柔和"}"#,
                journal: journal,
                findBean: { _ in nil }
            )
        }
        let revProp = try await DomainActionProposalValidator.validateReview(
            argumentsJSON: #"{"shotId":"shot-commit-1","rating":3,"taste":"平衡柔和"}"#,
            journal: journal,
            findBean: { _ in nil }
        )
        let rTok = try await tokens.putReview(proposal: revProp, journal: journal)
        #expect(try await tokens.saveReview(token: rTok, edited: revProp.after, journal: journal) == true)
        #expect(await journal.find(id: "shot-commit-1")?.notes.rating == 3)
        #expect(try await tokens.saveReview(token: rTok, edited: revProp.after, journal: journal) == false)

        // 5. ExtractionSamplesProjection.readAsync + path traversal shotId rejection
        #expect(ExtractionSamplesProjection.isValidShotId("../escape") == false)
        #expect(ExtractionSamplesProjection.isValidShotId("") == false)
        #expect(ExtractionSamplesProjection.isValidShotId(String(repeating: "a", count: 65)) == false)
        try await shotStore.saveSamples(id: "shot-commit-1", points: [
            ShotPoint(elapsedMs: 0, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, waterTenthsMl: 5, temperatureHundredthsC: 9300, weightHundredthsGram: 0, scaleFlowHundredths: 0, brewing: true, statusBits: 0x40),
        ])
        let asyncJSON = await ExtractionSamplesProjection.readAsync(
            shotId: "shot-commit-1",
            offset: 0,
            limit: 10,
            observations: { await journal.entries().map(\.observation) },
            loadSamples: { id in (try? await shotStore.loadSamples(id: id)) ?? [] }
        )
        #expect((try parseJSONObject(asyncJSON))["status"] as? String == "available")
    }
}
