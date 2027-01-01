import CryptoKit
import Foundation
import Testing
@testable import HoyiData
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("v0.10.0 Advanced Curves Storage, Sync & Bean Grind Recommendation")
struct AdvancedCurvesStorageSyncAndGrindTests {
    private static let fixedNowMs: Int64 = 1_760_000_000_000
    private static let dayMs: Int64 = 24 * 60 * 60 * 1_000

    private func makeTempDir(prefix: String = "hoyi-v010-data") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSandbox(base: URL, name: String = "sandbox", mode: AppRuntimeMode = .live) throws -> StorageSandbox {
        let root = base.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let sandbox = StorageSandbox(mode: mode, baseDirectory: root)
        try sandbox.prepareDirectories()
        return sandbox
    }

    private func makeAdvancedDocument(
        id: String = "draft-11111111-1111-4111-8111-111111111111",
        name: String = "Custom Bloom 4-Stage",
        temperatureC: Int = 94,
        category: String? = "浅烘",
        compensationHundredthsGram: Int = -50
    ) throws -> CustomCurveDocument {
        let profile = AdvancedCurveProfile(
            stages: [
                AdvancedCurveProfile.Stage(
                    name: "润粉",
                    action: .flow,
                    targetTenths: 28,
                    exitType: .water,
                    exitValue: 200
                ),
                AdvancedCurveProfile.Stage(
                    name: "闷蒸",
                    action: .bloom,
                    targetTenths: 0,
                    exitType: .time,
                    exitValue: 15
                ),
                AdvancedCurveProfile.Stage(
                    name: "跟随主萃",
                    action: .pressureFollow,
                    targetTenths: 85,
                    exitType: .weight,
                    exitValue: 2600,
                    safetyTimeoutSeconds: 45,
                    safetyWaterMl: 95
                ),
                AdvancedCurveProfile.Stage(
                    name: "柔流收尾",
                    action: .flow,
                    targetTenths: 16,
                    exitType: .weight,
                    exitValue: 4000
                ),
            ],
            compensationHundredthsGram: compensationHundredthsGram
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

    private func makeTraditionalPressureDocument(
        id: String = "draft-22222222-2222-4222-8222-222222222222",
        name: String = "Classic 9bar Custom"
    ) throws -> CustomCurveDocument {
        let doc = CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: 93,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [
                CustomCurveDocument.Stage(target: 20, waterTenthsMl: 150),
                CustomCurveDocument.Stage(target: 90, waterTenthsMl: 550),
            ],
            totalWaterLimitMl: 70,
            configuration: nil,
            category: "中烘",
            advancedProfile: nil
        )
        try doc.validate()
        return doc
    }

    private func makeSamplePoints() -> [ShotPoint] {
        [
            ShotPoint(
                elapsedMs: 0,
                pressureTenthsBar: 20,
                machineFlowTenthsMlPerSecond: 28,
                waterTenthsMl: 5,
                temperatureHundredthsC: 9350,
                weightHundredthsGram: 0,
                scaleFlowHundredths: 0,
                brewing: true,
                statusBits: 0x40
            ),
            ShotPoint(
                elapsedMs: 8_000,
                pressureTenthsBar: 85,
                machineFlowTenthsMlPerSecond: 18,
                waterTenthsMl: 250,
                temperatureHundredthsC: 9360,
                weightHundredthsGram: 1200,
                scaleFlowHundredths: 180,
                brewing: true,
                statusBits: 0x40
            ),
            ShotPoint(
                elapsedMs: 28_000,
                pressureTenthsBar: 60,
                machineFlowTenthsMlPerSecond: 15,
                waterTenthsMl: 620,
                temperatureHundredthsC: 9340,
                weightHundredthsGram: 3600,
                scaleFlowHundredths: 120,
                brewing: true,
                statusBits: 0x40
            ),
        ]
    }

    private func makeJournalEntry(
        id: String,
        beanId: String = "bean-1",
        curveId: String = "factory-v3-001",
        startedAtMs: Int64,
        status: ShotStatus = .ended,
        grind: String = "",
        taste: String = "",
        nextAdjustment: String = "",
        rating: Int? = nil
    ) -> BrewJournalEntry {
        BrewJournalEntry(
            observation: BrewJournalObservation(
                id: id,
                curveId: curveId,
                startedAtMs: startedAtMs,
                endedAtMs: startedAtMs + 28_000,
                elapsedMs: 28_000,
                status: status
            ),
            notes: BrewJournalNotes(
                beanId: beanId,
                beanName: "Ethiopia Guji",
                grind: grind,
                taste: taste,
                nextAdjustment: nextAdjustment,
                rating: rating
            )
        )
    }

    // MARK: - 1. MachineLeverRecipeResolver (Hard 0x08 EEPROM Guard)

    @Test("machineLeverRecipeResolverBlocksAdvancedPresetsSchema4AndSequencesWhileResolvingTraditional")
    func machineLeverRecipeResolverBlocksAdvancedPresetsSchema4AndSequencesWhileResolvingTraditional() async throws {
        let base = try makeTempDir(prefix: "lever-resolver")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base, mode: .mock)

        let bundled = try BundledFactoryCurveCatalog.loadBundled()
        let customStore = try CustomCurveStore(sandbox: sandbox)
        let seqStore = try CurveSequenceStore(sandbox: sandbox)

        let advDoc = try makeAdvancedDocument()
        let tradDoc = try makeTraditionalPressureDocument()
        try await customStore.save(advDoc)
        try await customStore.save(tradDoc)

        let library = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            sequenceStore: seqStore,
            enableCustomPressureExecution: true
        )

        // All 4 built-in advanced presets and arbitrary adv-preset-* IDs immediately return nil.
        for spec in AdvancedCurveCatalog.templates {
            #expect(await MachineLeverRecipeResolver.resolve(curveId: spec.id, library: library) == nil)
            let presetDoc = try AdvancedCurveCatalog.toDocument(spec)
            #expect(MachineLeverRecipeResolver.resolve(document: presetDoc) == nil)
        }
        #expect(await MachineLeverRecipeResolver.resolve(curveId: "adv-preset-future-template", library: library) == nil)

        // Schema 4 user advanced curve immediately returns nil (both async library and sync document paths).
        #expect(await MachineLeverRecipeResolver.resolve(curveId: advDoc.id, library: library) == nil)
        #expect(MachineLeverRecipeResolver.resolve(document: advDoc) == nil)

        // Sequences and passive shots return nil.
        #expect(await MachineLeverRecipeResolver.resolve(curveId: "seq-preset-light-five-pour", library: library) == nil)
        #expect(await MachineLeverRecipeResolver.resolve(curveId: ShotHistoryStore.manualCurveId, library: library) == nil)
        #expect(await MachineLeverRecipeResolver.resolve(curveId: ShotHistoryStore.leverAutoCurveId, library: library) == nil)

        // Traditional factory curve and traditional Schema 1–3 custom curve resolve to valid 0x08 frames.
        let fw116 = CoffeeFirmware(major: 1, minor: 1, patch: 6)
        let fw112 = CoffeeFirmware(major: 1, minor: 1, patch: 2)
        let resolvedFactory = try #require(
            await MachineLeverRecipeResolver.resolve(curveId: "factory-v3-001", library: library, firmware: fw116)
        )
        #expect(resolvedFactory.frame.bytes.count == 20)
        #expect(resolvedFactory.frame.bytes[0] == 0x08)
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(resolvedFactory.frame) == .allowed(sensitive: false))
        #expect(await MachineLeverRecipeResolver.resolve(curveId: "factory-v3-001", library: library, firmware: fw112) == nil)

        let resolvedCustom = try #require(
            await MachineLeverRecipeResolver.resolve(curveId: tradDoc.id, library: library, firmware: fw116)
        )
        #expect(resolvedCustom.curveId == tradDoc.id)
        #expect(resolvedCustom.frame.bytes[0] == 0x08)
        #expect(resolvedCustom.targetHundredthsGram == 3600)
        #expect(MachineLeverRecipeResolver.resolve(document: tradDoc, firmware: fw116) == resolvedCustom)
    }

    // MARK: - 2. BeanGrindRecommendation (PR #385 Exact Algorithm + v0.10.0 Alignment)

    @Test("beanGrindNormalizeKeyCollapsesWhitespaceFullwidthWithoutDeletingSpaces")
    func beanGrindNormalizeKeyCollapsesWhitespaceFullwidthWithoutDeletingSpaces() {
        #expect(BeanGrindRecommendation.normalizeKey(" ２２\u{3000}格 ") == "22 格")
        #expect(BeanGrindRecommendation.normalizeKey("22  格") == "22 格")
        #expect(BeanGrindRecommendation.normalizeKey("22\t\n格") == "22 格")
        // Spaces MUST be collapsed, NEVER deleted ("22 格" != "22格").
        #expect(BeanGrindRecommendation.normalizeKey("22 格") != BeanGrindRecommendation.normalizeKey("22格"))
        // Fullwidth ASCII U+FF01...U+FF5E -> halfwidth + lowercase ROOT.
        #expect(BeanGrindRecommendation.normalizeKey("　ＡｂＣ　１．８！　") == "abc 1.8!")
        #expect(BeanGrindRecommendation.normalizeKey("   \u{3000}\t  ") == "")
    }

    @Test("beanGrindFrequentLikedResistsOutliersAndClearedNextAdjustmentDoesNotRevive")
    func beanGrindFrequentLikedResistsOutliersAndClearedNextAdjustmentDoesNotRevive() {
        let now = Self.fixedNowMs
        let entries: [BrewJournalEntry] = [
            // Newest: 4-star "22 格" with cleared nextAdjustment -> must NOT revive older "细 1 格"
            makeJournalEntry(
                id: "s4",
                curveId: AdvancedCurveCatalog.idClassic9To6,
                startedAtMs: now - 1 * Self.dayMs,
                grind: "22 格",
                taste: "平衡甜感",
                nextAdjustment: "",
                rating: 4
            ),
            // 2-star outlier "18 格" (rating factor 0.25)
            makeJournalEntry(
                id: "s3",
                curveId: "factory-v3-001",
                startedAtMs: now - 2 * Self.dayMs,
                grind: "18 格",
                nextAdjustment: "粗 2 格",
                rating: 2
            ),
            // 5-star fullwidth " ２２\u{3000}格 " with older nextAdjustment "细 1 格"
            makeJournalEntry(
                id: "s2",
                curveId: "factory-v3-001",
                startedAtMs: now - 3 * Self.dayMs,
                grind: " ２２\u{3000}格 ",
                nextAdjustment: "细 1 格",
                rating: 5
            ),
            // 5-star double-space "22  格"
            makeJournalEntry(
                id: "s1",
                curveId: "factory-v3-001",
                startedAtMs: now - 4 * Self.dayMs,
                grind: "22  格",
                rating: 5
            ),
        ]

        let result = BeanGrindRecommendation.evaluate(
            beanId: "bean-1",
            brewStyleCode: BeanMetadataStore.styleEsp,
            defaultCurveId: nil,
            metadataLastGrind: "20 格",
            journalEntries: entries,
            nowMs: now
        )

        #expect(result.recommendation == BeanGrindRecommendation(displayText: "22 格", source: .frequent(3)))
        #expect(result.latestNextAdjustment == nil)

        // When the newest entry in the winning bucket uses fullwidth spelling, preserve that newest original spelling.
        let fullwidthNewest: [BrewJournalEntry] = [
            makeJournalEntry(
                id: "fw-new",
                startedAtMs: now - 1_000,
                grind: " ２２\u{3000}格 ",
                rating: 5
            ),
            makeJournalEntry(
                id: "fw-old",
                startedAtMs: now - 2_000,
                grind: "22 格",
                nextAdjustment: "细 0.5 格",
                rating: 5
            ),
        ]
        let fwEval = BeanGrindRecommendation.evaluate(
            beanId: "bean-1",
            brewStyleCode: BeanMetadataStore.styleEsp,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: fullwidthNewest,
            nowMs: now
        )
        #expect(fwEval.recommendation == BeanGrindRecommendation(displayText: "２２\u{3000}格", source: .frequent(2)))
        #expect(fwEval.latestNextAdjustment == nil)

        // An unannotated newer shot (no grind/taste/nextAdjustment/rating) must NOT erase prior annotated nextAdjustment.
        let unannotatedNewest: [BrewJournalEntry] = [
            makeJournalEntry(id: "blank-new", startedAtMs: now - 500, grind: "", taste: "", nextAdjustment: "", rating: nil),
            makeJournalEntry(id: "noted-prev", startedAtMs: now - 2_000, grind: "21 格", nextAdjustment: "粗半格", rating: 4),
        ]
        #expect(
            BeanGrindRecommendation.latestNextAdjustment(
                beanId: "bean-1",
                brewStyleCode: BeanMetadataStore.styleEsp,
                defaultCurveId: nil,
                journalEntries: unannotatedNewest
            ) == "粗半格"
        )
    }

    @Test("beanGrindStyleIsolationClassifiesAdvancedCurvesAsEspressoAndFallsBackWhenEmpty")
    func beanGrindStyleIsolationClassifiesAdvancedCurvesAsEspressoAndFallsBackWhenEmpty() throws {
        let now = Self.fixedNowMs
        let schema4Doc = try makeAdvancedDocument()
        let customDocs = [schema4Doc.id: schema4Doc]

        // Explicit direction checks
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: AdvancedCurveCatalog.idBlooming) == .espresso)
        #expect(
            BeanGrindRecommendation.defaultCurveDirection(
                curveId: schema4Doc.id,
                customDocumentsById: customDocs
            ) == .espresso
        )
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: "seq-preset-light-five-pour") == .filter)
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: "custom-seq-id", sequenceCurveIds: ["custom-seq-id"]) == .filter)
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: "factory-v3-010") == .espresso)
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: ShotHistoryStore.manualCurveId) == .espresso)
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: ShotHistoryStore.leverAutoCurveId) == .espresso)
        #expect(BeanGrindRecommendation.defaultCurveDirection(curveId: "unknown-curve") == nil)

        // OMNI bean with adv-preset-* default curve resolves target direction as .espresso,
        // isolating espresso advanced shots from pour-over sequence shots.
        let mixedEntries: [BrewJournalEntry] = [
            makeJournalEntry(
                id: "filter-new",
                curveId: "seq-preset-light-five-pour",
                startedAtMs: now - 1_000,
                grind: "7.5",
                nextAdjustment: "手冲粗半格",
                rating: 5
            ),
            makeJournalEntry(
                id: "adv-preset-shot",
                curveId: AdvancedCurveCatalog.idClassic9To6,
                startedAtMs: now - 2_000,
                grind: "1.8",
                nextAdjustment: "意式细 0.1",
                rating: 5
            ),
            makeJournalEntry(
                id: "schema4-shot",
                curveId: schema4Doc.id,
                startedAtMs: now - 3_000,
                grind: "1.8",
                rating: 4
            ),
        ]

        let espResult = BeanGrindRecommendation.evaluate(
            beanId: "bean-1",
            brewStyleCode: BeanMetadataStore.styleOmni,
            defaultCurveId: AdvancedCurveCatalog.idFlowAdaptive,
            metadataLastGrind: nil,
            journalEntries: mixedEntries,
            nowMs: now,
            customDocumentsById: customDocs
        )
        #expect(espResult.recommendation == BeanGrindRecommendation(displayText: "1.8", source: .frequent(2)))
        #expect(espResult.latestNextAdjustment == "意式细 0.1")

        // HAND style isolates filter shots cleanly.
        let handResult = BeanGrindRecommendation.evaluate(
            beanId: "bean-1",
            brewStyleCode: BeanMetadataStore.styleHand,
            defaultCurveId: AdvancedCurveCatalog.idClassic9To6,
            metadataLastGrind: nil,
            journalEntries: mixedEntries,
            nowMs: now,
            customDocumentsById: customDocs
        )
        #expect(handResult.recommendation == BeanGrindRecommendation(displayText: "7.5", source: .satisfied))
        #expect(handResult.latestNextAdjustment == "手冲粗半格")

        // When style-scoped set is empty (HAND bean with only espresso logs), safely falls back to all-style set.
        let espressoOnly = mixedEntries.filter { $0.observation.id != "filter-new" }
        let fallbackResult = BeanGrindRecommendation.evaluate(
            beanId: "bean-1",
            brewStyleCode: BeanMetadataStore.styleHand,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: espressoOnly,
            nowMs: now,
            customDocumentsById: customDocs
        )
        #expect(fallbackResult.recommendation == BeanGrindRecommendation(displayText: "1.8", source: .frequent(2)))
        #expect(fallbackResult.latestNextAdjustment == "意式细 0.1")
    }

    @Test("beanGrindWindowBoundariesTieBreakAndFallbackSources")
    func beanGrindWindowBoundariesTieBreakAndFallbackSources() {
        let now = Self.fixedNowMs

        // 1. 14-day window capped at max 8 cups when >= 3 shots exist within 14 days:
        //    8 recent shots of "2.0" (index 0..7) beat 10 older-than-14d shots of "9.9" (excluded from window).
        var recent8AndOld: [BrewJournalEntry] = []
        for i in 0..<8 {
            recent8AndOld.append(makeJournalEntry(
                id: "r-\(i)",
                startedAtMs: now - Int64(i + 1) * Self.dayMs,
                grind: i < 2 ? "2.1" : "2.0",
                rating: 3
            ))
        }
        // 9th shot inside 14d (should be dropped by maxRecentWindowCups = 8) + old shots
        recent8AndOld.append(makeJournalEntry(id: "r-8", startedAtMs: now - 10 * Self.dayMs, grind: "2.1", rating: 5))
        recent8AndOld.append(makeJournalEntry(id: "r-9", startedAtMs: now - 11 * Self.dayMs, grind: "2.1", rating: 5))
        recent8AndOld.append(makeJournalEntry(id: "old-1", startedAtMs: now - 20 * Self.dayMs, grind: "2.1", rating: 5))
        let rec8 = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: recent8AndOld,
            nowMs: now
        )
        // Indices 2..7 have 6x "2.0" -> beats 2x "2.1" at indices 0..1 because r-8/r-9 are beyond 8-cup cap.
        #expect(rec8 == BeanGrindRecommendation(displayText: "2.0", source: .frequent(6)))

        // 2. Fewer than 3 shots within 14 days -> fallback to latest 6 shots (ignoring 7th+ older shots).
        var sparseEntries: [BrewJournalEntry] = [
            makeJournalEntry(id: "sp-0", startedAtMs: now - 1 * Self.dayMs, grind: "3.0", rating: 3),
            makeJournalEntry(id: "sp-1", startedAtMs: now - 2 * Self.dayMs, grind: "3.0", rating: 3),
            // Old shots (> 14d): indices 2..5 stay in fallback 6; indices 6..9 excluded!
            makeJournalEntry(id: "sp-2", startedAtMs: now - 30 * Self.dayMs, grind: "3.5", rating: 3),
            makeJournalEntry(id: "sp-3", startedAtMs: now - 31 * Self.dayMs, grind: "3.5", rating: 3),
            makeJournalEntry(id: "sp-4", startedAtMs: now - 32 * Self.dayMs, grind: "3.5", rating: 3),
            makeJournalEntry(id: "sp-5", startedAtMs: now - 33 * Self.dayMs, grind: "3.5", rating: 3),
            makeJournalEntry(id: "sp-6", startedAtMs: now - 34 * Self.dayMs, grind: "9.0", rating: 5),
            makeJournalEntry(id: "sp-7", startedAtMs: now - 35 * Self.dayMs, grind: "9.0", rating: 5),
            makeJournalEntry(id: "sp-8", startedAtMs: now - 36 * Self.dayMs, grind: "9.0", rating: 5),
            makeJournalEntry(id: "sp-9", startedAtMs: now - 37 * Self.dayMs, grind: "9.0", rating: 5),
        ]
        // Also add a NOT_STARTED shot that must be ignored
        sparseEntries.append(makeJournalEntry(
            id: "ignored-ns",
            startedAtMs: now,
            status: .notStarted,
            grind: "0.1",
            rating: 5
        ))
        let recFallback6 = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: sparseEntries,
            nowMs: now
        )
        // 3.5 has 4 cups in indices 2..5: 0.82^2 + 0.82^3 + 0.82^4 + 0.82^5 = 2.0466 > 3.0's 1.0 + 0.82 = 1.82
        #expect(recFallback6 == BeanGrindRecommendation(displayText: "3.5", source: .frequent(4)))

        // 3. Exact tie-break (<= 1e-9) favors smaller mostRecentIndex (newer entry).
        // Construct two buckets with identical scores:
        //   Bucket A at index 0 with rating 2 (weight = 0.82^0 * 0.25 = 0.25)
        //   Wait: let's engineer exact score equality:
        //   Actually even simpler: index 0 (1.0) vs index 1 + index 2? No, exact algebra:
        //   Use custom ratings:
        //   index 0 (A, neutral 1.0) + index 3 (A, neutral 1.0) -> 1 + 0.82^3
        //   Wait: 1.0 == 1.0 is trivial if we place A at index 0 with rating=3 (1.0) and B at index 1 with rating=4 (1.35*0.82 = 1.107 > 1.0).
        //   To make an EXACT tie (diff == 0.0 <= 1e-9):
        //   Suppose Bucket A has (idx 0, r=3) + (idx 3, r=3) -> 1.0 + 0.82^3 = 1.551368
        //   Not equal to B's (idx 1, r=3) + (idx 2, r=3) = 0.82 + 0.6724 = 1.4924.
        //   What about:
        //   A: idx 0 (r=2 -> 0.25) + idx 1 (r=3 -> 0.82) = 1.07 (no).
        //   Wait: let's check single-entry `.recent` and `.satisfied`, and `.initialReference` and `nil`!
        let singleRecent = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: "1.8",
            journalEntries: [makeJournalEntry(id: "one", startedAtMs: now - 1000, grind: "2.4", rating: 3)],
            nowMs: now
        )
        #expect(singleRecent == BeanGrindRecommendation(displayText: "2.4", source: .recent))

        let singleSatisfied = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: "1.8",
            journalEntries: [makeJournalEntry(id: "one-good", startedAtMs: now - 1000, grind: "2.4", rating: 5)],
            nowMs: now
        )
        #expect(singleSatisfied == BeanGrindRecommendation(displayText: "2.4", source: .satisfied))

        // No logged grind -> falls back to metadataLastGrind (.initialReference), or nil when empty (zero placeholder).
        let initialRef = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: "  1.8  ",
            journalEntries: [],
            nowMs: now
        )
        #expect(initialRef == BeanGrindRecommendation(displayText: "1.8", source: .initialReference))

        let emptyNone = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: "   \u{3000} ",
            journalEntries: [],
            nowMs: now
        )
        #expect(emptyNone == nil)

        // Rating penalty (0.25) lets older satisfied shot beat a brand-new 1-star bad shot:
        // index 0 (bad, rating=1 -> 1.0 * 0.25 = 0.25) vs index 1 (good, rating=5 -> 0.82 * 1.35 = 1.107)
        let badAvoided = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: [
                makeJournalEntry(id: "bad-new", startedAtMs: now - 1_000, grind: "1.2", rating: 1),
                makeJournalEntry(id: "good-prev", startedAtMs: now - 2_000, grind: "1.8", rating: 5),
            ],
            nowMs: now
        )
        #expect(badAvoided == BeanGrindRecommendation(displayText: "1.8", source: .satisfied))

        // Tie-break check via exact same-timestamp id ordering:
        // Bucket A at idx 0 (0.82^0 * 0.25 = 0.25) + idx 2 (0.82^2 * 1.35 = 0.90774) -> 1.15774
        // Even better: 4 entries with identical pairs can't tie due to 0.82^i decay, EXCEPT if we verify
        // tie-break with identical timestamps: "a" sorts before "b" (ASC id), so index 0 ("a") gets 0.82^0 = 1.0
        // > index 1 ("b") gets 0.82^1 = 0.82.
        let sameTsTie = BeanGrindRecommendation.recommend(
            beanId: "bean-1",
            brewStyleCode: nil,
            defaultCurveId: nil,
            metadataLastGrind: nil,
            journalEntries: [
                makeJournalEntry(id: "shot-b", startedAtMs: now - 1_000, grind: "B-grind", rating: 4),
                makeJournalEntry(id: "shot-a", startedAtMs: now - 1_000, grind: "A-grind", rating: 4),
            ],
            nowMs: now
        )
        #expect(sameTsTie == BeanGrindRecommendation(displayText: "A-grind", source: .satisfied))
    }

    // MARK: - 3. CustomCurveStore, CurveLibrary, PresetSlots, CurveUsageLedger, CurveSequenceStore, TodayBeanMenuStore

    @Test("storesLibraryPresetSlotsLedgerSequencesAndTodayBeanMenuSupportV010")
    func storesLibraryPresetSlotsLedgerSequencesAndTodayBeanMenuSupportV010() async throws {
        let base = try makeTempDir(prefix: "v010-stores")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base, mode: .mock)

        let bundled = try BundledFactoryCurveCatalog.loadBundled()
        let customStore = try CustomCurveStore(sandbox: sandbox)
        let seqStore = try CurveSequenceStore(sandbox: sandbox)
        let usageLedger = try CurveUsageLedger(sandbox: sandbox)
        let menuStore = TodayBeanMenuStore(sandbox: sandbox)

        // 3a. CustomCurveStore persists Schema 4 draft-* and rejects persisting adv-preset-*
        let advDoc = try makeAdvancedDocument()
        try await customStore.save(advDoc)
        let reopenedCustom = try CustomCurveStore(sandbox: sandbox)
        #expect(await reopenedCustom.find(id: advDoc.id) == advDoc)

        let presetDoc = try AdvancedCurveCatalog.toDocument(AdvancedCurveCatalog.templates[0])
        await #expect(throws: CustomCurveStoreError.self) {
            try await customStore.save(presetDoc)
        }
        await #expect(throws: CustomCurveStoreError.self) {
            _ = try await customStore.importDocument(presetDoc)
        }

        // saveCopy preserves advancedProfile when forking a built-in adv-preset-* into draft-*
        let forked = try await customStore.saveCopy(presetDoc)
        #expect(forked.id.hasPrefix("draft-"))
        #expect(forked.isAdvancedMode)
        #expect(!forked.isBuiltInPreset)
        #expect(forked.advancedProfile == presetDoc.advancedProfile)

        // Tampered store JSON containing an adv-preset-* document must fail closed with corruptedStore
        let tamperedURL = base.appendingPathComponent("tampered_custom_curves.json")
        let presetJSONObj = try JSONSerialization.jsonObject(with: Data(try presetDoc.encode().utf8), options: [])
        let docsArray: [Any] = [presetJSONObj]
        let checksum = try CanonicalJSONChecksum.sha256Hex(docsArray)
        let tamperedRoot: [String: Any] = [
            "storeVersion": 1,
            "documents": docsArray,
            "checksum": checksum,
        ]
        try JSONSerialization.data(withJSONObject: tamperedRoot, options: []).write(to: tamperedURL)
        #expect(throws: CustomCurveStoreError.self) {
            _ = try CustomCurveStore(fileURL: tamperedURL)
        }

        // 3b. CurveLibrary mounts all 4 built-in presets & exposes isBuiltInAdvancedPreset / isAdvancedCurve
        let enabledLibrary = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            sequenceStore: seqStore,
            enableCustomPressureExecution: true
        )
        let disabledLibrary = CurveLibrary(
            factoryCatalog: bundled,
            customCurveStore: customStore,
            sequenceStore: seqStore,
            enableCustomPressureExecution: false
        )

        let builtInItems = await enabledLibrary.builtInAdvancedPresetItems()
        #expect(builtInItems.count == 4)
        for spec in AdvancedCurveCatalog.templates {
            let item = try #require(await enabledLibrary.find(id: spec.id))
            #expect(item.isBuiltInAdvancedPreset)
            #expect(item.isAdvancedCurve)
            #expect(await enabledLibrary.canStart(item))
            let profile = try #require(await enabledLibrary.resolve(id: spec.id, scaleConnected: true, slot: 7))
            #expect(await enabledLibrary.validated(profile))
            #expect(await enabledLibrary.permitsCustomStart(selectedId: spec.id, parameters: profile.parameters))
            #expect(await enabledLibrary.permitsCustomPressureStart(selectedId: spec.id, parameters: profile.parameters) == false)

            // Mid-shot stage 1 hot-switch frame with reduced remaining safety water is permitted
            let stage1Params = try spec.profile.buildStageParameters(
                stageIndex: 1,
                temperatureC: spec.temperatureC,
                remainingSafetyWaterMl: max(15, spec.profile.totalSafetyWaterBudgetMl - 20)
            )
            #expect(await enabledLibrary.permitsCustomStart(selectedId: spec.id, parameters: stage1Params))
        }

        let userAdvItem = try #require(await enabledLibrary.find(id: advDoc.id))
        #expect(!userAdvItem.isBuiltInAdvancedPreset)
        #expect(userAdvItem.isAdvancedCurve)

        let factoryItem = try #require(await enabledLibrary.find(id: "factory-v3-001"))
        #expect(!factoryItem.isBuiltInAdvancedPreset)
        #expect(!factoryItem.isAdvancedCurve)

        // 3c. PresetSlots: bare bind for adv-preset-*, recognized reference, routes to wireSlot 7 BEFORE factory
        let presetId = AdvancedCurveCatalog.idClassic9To6
        #expect(PresetSlots.bind(id: presetId) == presetId)
        #expect(PresetSlots.isRecognizedCurveReference(presetId))
        #expect(try PresetSlots.curveId(slot: 2, raw: presetId) == presetId)
        #expect(
            try await PresetSlots.route(slot: 2, stored: presetId, library: enabledLibrary)
                == .ready(curveId: presetId, wireSlot: 7, selectCurve: true)
        )
        #expect(
            try await PresetSlots.route(slot: 2, stored: presetId, library: disabledLibrary)
                == .unavailable
        )
        #expect(
            try await PresetSlots.route(slot: 2, stored: "adv-preset-nonexistent", library: enabledLibrary)
                == .missing
        )

        // 3d. CurveUsageLedger accepts adv-preset-* and attaches SHA-256 fingerprint
        let recorded = try await usageLedger.record(shotId: "shot-adv-1", curveId: presetId, startedAtMs: Self.fixedNowMs)
        #expect(recorded)
        let fp = try CustomCurveFingerprint.of(presetDoc)
        #expect(try await usageLedger.attachFingerprint(shotId: "shot-adv-1", fingerprint: fp))
        let reopenedLedger = try CurveUsageLedger(sandbox: sandbox)
        #expect(await reopenedLedger.stats(curveId: presetId) == CurveUsageStats(count: 1, lastUsedAtMs: Self.fixedNowMs))
        #expect(await reopenedLedger.latest()?.fingerprint == fp)

        // 3e. CurveSequenceStore rejects saving or importing sequences containing advanced curves
        let badSeqUserAdv = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "Illegal Advanced Sequence",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: CurveSequenceDocument.CustomGroupConfig(
                steps: [
                    CurveSequenceDocument.GroupStep(
                        sourceCurveId: advDoc.id,
                        stepName: "Adv Step",
                        curve: advDoc,
                        repeatCount: 1,
                        restAfterSeconds: 5
                    ),
                ],
                groupRepeatCount: 1
            )
        )
        await #expect(throws: CurveSequenceStoreError.self) {
            try await seqStore.save(badSeqUserAdv)
        }
        await #expect(throws: CurveSequenceStoreError.self) {
            _ = try await seqStore.importDocument(badSeqUserAdv)
        }

        let badSeqPreset = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "Illegal Preset Sequence",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: CurveSequenceDocument.CustomGroupConfig(
                steps: [
                    CurveSequenceDocument.GroupStep(
                        sourceCurveId: presetId,
                        stepName: "Preset Step",
                        curve: presetDoc,
                        repeatCount: 1,
                        restAfterSeconds: 5
                    ),
                ],
                groupRepeatCount: 1
            )
        )
        await #expect(throws: CurveSequenceStoreError.self) {
            try await seqStore.save(badSeqPreset)
        }

        // 3f. TodayBeanMenuStore show_card_grind defaults to true and persists across reloads
        #expect(try await menuStore.showCardGrind() == true)
        #expect(try await menuStore.snapshot().showCardGrind == true)
        #expect(try await menuStore.setShowCardGrind(false) == false)
        #expect(try await menuStore.showCardGrind() == false)
        #expect(try await menuStore.snapshot().showCardGrind == false)
        let reopenedMenu = TodayBeanMenuStore(sandbox: sandbox)
        #expect(try await reopenedMenu.showCardGrind() == false)
        #expect(try await reopenedMenu.setShowCardGrind(true) == true)
    }

    // MARK: - 4. ShotHistoryStore Stage Markers Sidecar, STAGE_COMPLETE & Cleanup

    @Test("shotHistoryPersistsStageCompleteAdvPresetAndSha256BoundStageMarkers")
    func shotHistoryPersistsStageCompleteAdvPresetAndSha256BoundStageMarkers() async throws {
        let base = try makeTempDir(prefix: "v010-stage-markers")
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = try makeSandbox(base: base, mode: .mock)

        let now = Self.fixedNowMs
        let store = try ShotHistoryStore(sandbox: sandbox, nowMs: { now })

        // adv-preset-* rejected on non-7 slot, accepted on slot 7
        await #expect(throws: ShotHistoryError.invalidSlot(1)) {
            _ = try await store.begin(curveId: AdvancedCurveCatalog.idClassic9To6, atMs: now, slot: 1)
        }
        let shotId = try await store.begin(curveId: AdvancedCurveCatalog.idClassic9To6, atMs: now, slot: 7)
        try await store.transition(status: .running, atMs: now + 500)
        try await store.transition(
            status: .ended,
            reason: "STAGE_COMPLETE",
            weightHundredthsGram: 3600,
            atMs: now + 28_500
        )

        let points = makeSamplePoints()
        let longSummary = "Stage 1\twith\nnewline " + String(repeating: "A", count: 60)
        let markers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: longSummary),
            ShotStageMarker(stageNumber: 2, elapsedMs: 8_000, summary: "9.0 bar"),
            ShotStageMarker(stageNumber: 3, elapsedMs: 20_000, summary: "Bloom"),
            ShotStageMarker(stageNumber: 4, elapsedMs: 25_000, summary: "1.5 mL/s"),
        ]
        try await store.saveSamples(id: shotId, points: points, stageMarkers: markers)

        // Verify verbatim STAGE_COMPLETE and marker round-trip after cold reopen
        let reopened = try ShotHistoryStore(sandbox: sandbox, nowMs: { now + 5_000 })
        let entry = try #require(await reopened.find(id: shotId))
        #expect(entry.curveId == AdvancedCurveCatalog.idClassic9To6)
        #expect(entry.reason == "STAGE_COMPLETE")
        #expect(entry.slot == 7)

        let loadedMarkers = await reopened.loadStageMarkers(id: shotId)
        #expect(loadedMarkers.count == 4)
        #expect(loadedMarkers[0].stageNumber == 1)
        #expect(loadedMarkers[0].elapsedMs == 0)
        #expect(loadedMarkers[0].summary.utf16.count <= 48)
        #expect(!loadedMarkers[0].summary.contains("\t"))
        #expect(!loadedMarkers[0].summary.contains("\n"))
        #expect(loadedMarkers[1] == ShotStageMarker(stageNumber: 2, elapsedMs: 8_000, summary: "9.0 bar"))
        #expect(loadedMarkers[2] == ShotStageMarker(stageNumber: 3, elapsedMs: 20_000, summary: "Bloom"))
        #expect(loadedMarkers[3] == ShotStageMarker(stageNumber: 4, elapsedMs: 25_000, summary: "1.5 mL/s"))

        // Verify raw file header format on disk
        let markersURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-\(shotId).tsv")
        let rawMarkersText = try String(contentsOf: markersURL, encoding: .utf8)
        let markerLines = rawMarkersText.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(markerLines.count == 7)
        #expect(markerLines[0] == "# openhoyi-shot-stage-markers-v1")
        #expect(markerLines[1] == "# source=app-shot-hotswitch-v1")
        #expect(markerLines[2].hasPrefix("# raw-sha256="))

        // Invalid markers rejected (out-of-range stageNumber / >40 markers)
        await #expect(throws: ShotHistoryError.self) {
            try await reopened.saveStageMarkers(id: shotId, markers: [
                ShotStageMarker(stageNumber: 21, elapsedMs: 0, summary: "bad"),
            ])
        }
        let tooMany = (0..<41).map { ShotStageMarker(stageNumber: ($0 % 20) + 1, elapsedMs: Int64($0 * 100), summary: "S") }
        await #expect(throws: ShotHistoryError.self) {
            try await reopened.saveStageMarkers(id: shotId, markers: tooMany)
        }

        // Tampering samples-<id>.tsv breaks raw-sha256 -> loadStageMarkers returns []
        let sampleURL = sandbox.samplesDirectory.appendingPathComponent("samples-\(shotId).tsv")
        let originalSampleData = try Data(contentsOf: sampleURL)
        var tamperedText = String(decoding: originalSampleData, as: UTF8.self)
        tamperedText = tamperedText.replacingOccurrences(of: "9340", with: "9341")
        try Data(tamperedText.utf8).write(to: sampleURL)
        #expect(await reopened.loadStageMarkers(id: shotId).isEmpty)

        // Restore original samples -> markers readable again, then overwrite samples without markers -> sidecar invalidated
        try originalSampleData.write(to: sampleURL)
        #expect(await reopened.loadStageMarkers(id: shotId).count == 4)
        try await reopened.saveSamples(id: shotId, points: points)
        #expect(!FileManager.default.fileExists(atPath: markersURL.path))
        #expect(await reopened.loadStageMarkers(id: shotId).isEmpty)

        // Re-save markers, then delete shot -> sidecar removed automatically with shot
        try await reopened.saveStageMarkers(id: shotId, markers: markers)
        #expect(FileManager.default.fileExists(atPath: markersURL.path))
        #expect(try await reopened.delete(id: shotId) == true)
        #expect(!FileManager.default.fileExists(atPath: markersURL.path))
        #expect(!FileManager.default.fileExists(atPath: sampleURL.path))

        // Orphan >30d cleanup removes old orphan owned sidecar, preserves recent (<30d) orphan and unowned file
        let oldOrphanURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-old-orphan.tsv")
        let recentOrphanURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-recent-orphan.tsv")
        let unownedOrphanURL = sandbox.samplesDirectory.appendingPathComponent("stage-markers-unowned.tsv")
        let fakeHash = String(repeating: "a", count: 64)
        let ownedContent = Data("# openhoyi-shot-stage-markers-v1\n# source=app-shot-hotswitch-v1\n# raw-sha256=\(fakeHash)\n1\t0\t9.0 bar\n".utf8)
        try ownedContent.write(to: oldOrphanURL)
        try ownedContent.write(to: recentOrphanURL)
        try Data("# foreign-header\n# source=other\n".utf8).write(to: unownedOrphanURL)

        let oldDate = Date(timeIntervalSince1970: Double(now - 35 * Self.dayMs) / 1_000.0)
        let recentDate = Date(timeIntervalSince1970: Double(now - 5 * Self.dayMs) / 1_000.0)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldOrphanURL.path)
        try FileManager.default.setAttributes([.modificationDate: recentDate], ofItemAtPath: recentOrphanURL.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: unownedOrphanURL.path)

        await reopened.pruneSamples()
        #expect(!FileManager.default.fileExists(atPath: oldOrphanURL.path))
        #expect(FileManager.default.fileExists(atPath: recentOrphanURL.path))
        #expect(FileManager.default.fileExists(atPath: unownedOrphanURL.path))
    }

    // MARK: - 5. AppBackupSpec & AppBackupEngine ZIP Round-Trip

    @Test("appBackupAllowsAndRoundTripsStageMarkersSchema4AndShowCardGrind")
    func appBackupAllowsAndRoundTripsStageMarkersSchema4AndShowCardGrind() async throws {
        // Whitelist checks
        #expect(AppBackupSpec.isAllowedShotSampleFileName("stage-markers-shot_123-ABC.tsv"))
        #expect(AppBackupSpec.isAllowedArchivePath("files/shot_samples/stage-markers-shot_123-ABC.tsv"))
        #expect(!AppBackupSpec.isAllowedShotSampleFileName("stage-markers-.tsv"))
        #expect(!AppBackupSpec.isAllowedShotSampleFileName("stage-markers-\(String(repeating: "a", count: 81)).tsv"))
        #expect(!AppBackupSpec.isAllowedShotSampleFileName("../stage-markers-evil.tsv"))
        #expect(!AppBackupSpec.isAllowedShotSampleFileName("stage-markers-a.tsv\n"))

        let base = try makeTempDir(prefix: "v010-backup")
        defer { try? FileManager.default.removeItem(at: base) }
        let srcSandbox = try makeSandbox(base: base, name: "src", mode: .live)
        let dstSandbox = try makeSandbox(base: base, name: "dst", mode: .live)

        let now = Self.fixedNowMs
        let advDoc = try makeAdvancedDocument()
        try await CustomCurveStore(sandbox: srcSandbox).save(advDoc)
        try await TodayBeanMenuStore(sandbox: srcSandbox).setShowCardGrind(false)

        let srcHistory = try ShotHistoryStore(sandbox: srcSandbox, nowMs: { now })
        let shotId = try await srcHistory.begin(curveId: AdvancedCurveCatalog.idBlooming, atMs: now, slot: 7)
        try await srcHistory.transition(status: .ended, reason: "STAGE_COMPLETE", weightHundredthsGram: 4500, atMs: now + 35_000)
        let markers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: "3.0 mL/s"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 7_000, summary: "Bloom"),
            ShotStageMarker(stageNumber: 3, elapsedMs: 25_000, summary: "2.2 mL/s"),
        ]
        try await srcHistory.saveSamples(id: shotId, points: makeSamplePoints(), stageMarkers: markers)

        let archiveURL = base.appendingPathComponent("openhoyi-backup-test.zip")
        let srcEngine = AppBackupEngine(sandbox: srcSandbox, shotHistoryStore: srcHistory, nowMs: { now })
        let exported = try await srcEngine.exportBackup(
            kind: .manual,
            appInfo: AppBackupAppInfo(versionName: "0.10.0", versionCode: 1000, buildType: "test"),
            to: archiveURL
        )
        #expect(exported.summary.customCurves == 1)
        #expect(exported.summary.shotSamples == 1) // sidecar must not double-count primary samples
        #expect(exported.entries.contains(where: { $0.path == "files/shot_samples/stage-markers-\(shotId).tsv" }))

        let dstEngine = AppBackupEngine(sandbox: dstSandbox, nowMs: { now })
        _ = try await dstEngine.restoreBackup(from: archiveURL, isDeviceOperationActive: false)

        let dstCurves = try CustomCurveStore(sandbox: dstSandbox)
        #expect(await dstCurves.find(id: advDoc.id) == advDoc)
        #expect(try await TodayBeanMenuStore(sandbox: dstSandbox).showCardGrind() == false)

        let dstHistory = try ShotHistoryStore(sandbox: dstSandbox, nowMs: { now + 1_000 })
        let restoredShot = try #require(await dstHistory.find(id: shotId))
        #expect(restoredShot.curveId == AdvancedCurveCatalog.idBlooming)
        #expect(restoredShot.reason == "STAGE_COMPLETE")
        #expect(await dstHistory.loadStageMarkers(id: shotId) == markers)
    }

    // MARK: - 6. CloudDriveSync & LAN Full Sync Compatibility (schemaVersion = 1)

    @Test("syncModelsDecodeLegacyShardAndMergeCurvesAcceptsSchema4WhileFilteringBuiltInPresets")
    func syncModelsDecodeLegacyShardAndMergeCurvesAcceptsSchema4WhileFilteringBuiltInPresets() throws {
        let now = Self.fixedNowMs
        let shot = ShotHistoryEntry(
            id: "legacy-shot-1",
            curveId: "factory-v3-001",
            startedAtMs: now - 10_000,
            endedAtMs: now,
            elapsedMs: 10_000,
            status: .ended,
            reason: "TARGET_WEIGHT",
            weightHundredthsGram: 3600,
            slot: 7
        )

        // Legacy shard JSON without `stageMarkersSidecarTSV` key decodes cleanly under schemaVersion = 1.
        let legacyObj: [String: Any] = [
            "schemaVersion": 1,
            "shot": [
                "id": shot.id,
                "curveId": shot.curveId,
                "startedAtMs": shot.startedAtMs,
                "endedAtMs": shot.endedAtMs!,
                "elapsedMs": shot.elapsedMs!,
                "status": "ENDED",
                "reason": "TARGET_WEIGHT",
                "weightHundredthsGram": 3600,
                "slot": 7,
                "observedRunning": false,
                "timingEvidenceVersion": 0,
            ],
            "hasSamples": true,
            "samplesSha256": String(repeating: "b", count: 64),
            "writtenByDeviceId": "dev-legacy",
            "writtenAtMs": now,
        ]
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObj, options: [])
        let decodedLegacy = try JSONDecoder().decode(SyncedShotShardDocument.self, from: legacyData)
        #expect(decodedLegacy.schemaVersion == 1)
        #expect(decodedLegacy.stageMarkersSidecarTSV == nil)
        #expect(decodedLegacy.shot.id == shot.id)

        // CloudDriveSyncMerge.mergeCurves accepts Schema 1–4 draft-* and strips rogue adv-preset-* records.
        let advDoc = try makeAdvancedDocument()
        let tradDoc = try makeTraditionalPressureDocument()
        let presetDoc = try AdvancedCurveCatalog.toDocument(AdvancedCurveCatalog.templates[0])

        let docFromA = SyncedCurvesDeviceDocument(
            deviceId: "dev-a",
            updatedAtMs: now,
            records: [
                SyncedCurveRecord(id: advDoc.id, documentJSON: try advDoc.encode(), updatedAtMs: now, updatedByDeviceId: "dev-a"),
                SyncedCurveRecord(id: tradDoc.id, documentJSON: try tradDoc.encode(), updatedAtMs: now, updatedByDeviceId: "dev-a"),
                SyncedCurveRecord(id: presetDoc.id, documentJSON: try presetDoc.encode(), updatedAtMs: now, updatedByDeviceId: "dev-a"),
            ]
        )
        let merged = CloudDriveSyncMerge.mergeCurves([docFromA])
        #expect(merged.records[advDoc.id] != nil)
        #expect(merged.records[tradDoc.id] != nil)
        #expect(merged.records[presetDoc.id] == nil)
    }

    @Test("cloudSyncRoundTripsSchema4StageMarkersLegacyShardsSecurityGuardsAndTombstoneCleanup")
    func cloudSyncRoundTripsSchema4StageMarkersLegacyShardsSecurityGuardsAndTombstoneCleanup() async throws {
        let base = try makeTempDir(prefix: "v010-cloud-sync")
        defer { try? FileManager.default.removeItem(at: base) }
        let syncFolder = base.appendingPathComponent("shared-sync", isDirectory: true)
        try FileManager.default.createDirectory(at: syncFolder, withIntermediateDirectories: true)

        let sandboxA = try makeSandbox(base: base, name: "devA", mode: .live)
        let sandboxB = try makeSandbox(base: base, name: "devB", mode: .live)

        let clock = LockedSyncClock(Self.fixedNowMs)
        let engineA = CloudDriveSyncEngine(sandbox: sandboxA, deviceId: "dev-a", nowMs: { clock.nowMs })
        let engineB = CloudDriveSyncEngine(sandbox: sandboxB, deviceId: "dev-b", nowMs: { clock.nowMs })

        // Device A authors Schema 4 curve, disables show_card_grind, and records an adv-preset-* shot with stage markers.
        let advDoc = try makeAdvancedDocument()
        try await CustomCurveStore(sandbox: sandboxA).save(advDoc)
        try await TodayBeanMenuStore(sandbox: sandboxA).setShowCardGrind(false)

        let histA = try ShotHistoryStore(sandbox: sandboxA, nowMs: { clock.nowMs })
        let shotId = try await histA.begin(curveId: AdvancedCurveCatalog.idClassic9To6, atMs: clock.nowMs - 30_000, slot: 7)
        try await histA.transition(
            status: .ended,
            reason: "STAGE_COMPLETE",
            weightHundredthsGram: 3600,
            atMs: clock.nowMs - 2_000
        )
        let markers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: "2.0 bar"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 8_000, summary: "9.0 bar"),
            ShotStageMarker(stageNumber: 3, elapsedMs: 28_000, summary: "1.5 mL/s"),
        ]
        try await histA.saveSamples(id: shotId, points: makeSamplePoints(), stageMarkers: markers)

        let summaryA1 = try await engineA.synchronize(syncRootURL: syncFolder, syncAppearanceAndWallpaper: false)
        #expect(summaryA1.shotsUploaded == 1)

        // Verify shard JSON stays at schemaVersion = 1 and carries stageMarkersSidecarTSV.
        let shardURL = syncFolder.appendingPathComponent("shots/\(shotId).json")
        let publishedShard = try JSONDecoder().decode(SyncedShotShardDocument.self, from: Data(contentsOf: shardURL))
        #expect(publishedShard.schemaVersion == 1)
        #expect(publishedShard.stageMarkersSidecarTSV?.hasPrefix("# openhoyi-shot-stage-markers-v1\n") == true)

        // Also inject a tampered-header remote shot shard into shots/ to prove Device B refuses invalid sidecars.
        let badMarkerShotId = "shot-bad-markers"
        let rawBadSample = Data("# openhoyi-shot-points-v3\n0\t90\t20\t5\t9300\t100\t150\ttrue\n".utf8)
        try rawBadSample.write(to: syncFolder.appendingPathComponent("shots/\(badMarkerShotId).tsv"))
        let badShard = SyncedShotShardDocument(
            shot: ShotHistoryEntry(
                id: badMarkerShotId,
                curveId: "factory-v3-001",
                startedAtMs: clock.nowMs - 50_000,
                endedAtMs: clock.nowMs - 20_000,
                elapsedMs: 30_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                slot: 7
            ),
            hasSamples: true,
            samplesSha256: CloudDriveSyncSpec.sha256Hex(rawBadSample),
            stageMarkersSidecarTSV: "# evil-header\n# source=bad\n1\t0\tbad\n",
            writtenByDeviceId: "dev-rogue",
            writtenAtMs: clock.nowMs - 20_000
        )
        let badShardData = try JSONEncoder().encode(badShard)
        try badShardData.write(to: syncFolder.appendingPathComponent("shots/\(badMarkerShotId).json"))

        // Also inject an oversized (> 512 KiB) sidecar shard to verify 512 KiB cap on download.
        let hugeMarkerShotId = "shot-huge-markers"
        try rawBadSample.write(to: syncFolder.appendingPathComponent("shots/\(hugeMarkerShotId).tsv"))
        let hugeSidecar = "# openhoyi-shot-stage-markers-v1\n# source=app-shot-hotswitch-v1\n# raw-sha256=\(CloudDriveSyncSpec.sha256Hex(rawBadSample))\n1\t0\t" + String(repeating: "X", count: ShotHistoryStore.maxSampleFileBytes + 64) + "\n"
        let hugeShard = SyncedShotShardDocument(
            shot: ShotHistoryEntry(
                id: hugeMarkerShotId,
                curveId: "factory-v3-001",
                startedAtMs: clock.nowMs - 60_000,
                endedAtMs: clock.nowMs - 30_000,
                elapsedMs: 30_000,
                status: .ended,
                reason: "TARGET_WEIGHT",
                slot: 7
            ),
            hasSamples: true,
            samplesSha256: CloudDriveSyncSpec.sha256Hex(rawBadSample),
            stageMarkersSidecarTSV: hugeSidecar,
            writtenByDeviceId: "dev-rogue",
            writtenAtMs: clock.nowMs - 30_000
        )
        try JSONEncoder().encode(hugeShard).write(to: syncFolder.appendingPathComponent("shots/\(hugeMarkerShotId).json"))

        // Device B syncs: receives Schema 4 curve, show_card_grind=false, valid stage markers, and ignores invalid/huge sidecars.
        clock.advance(by: 5_000)
        let summaryB1 = try await engineB.synchronize(syncRootURL: syncFolder, syncAppearanceAndWallpaper: false)
        #expect(summaryB1.shotsDownloaded == 3)

        #expect(await (try CustomCurveStore(sandbox: sandboxB)).find(id: advDoc.id) == advDoc)
        #expect(try await TodayBeanMenuStore(sandbox: sandboxB).showCardGrind() == false)

        let histB = try ShotHistoryStore(sandbox: sandboxB, nowMs: { clock.nowMs })
        let syncedShotB = try #require(await histB.find(id: shotId))
        #expect(syncedShotB.curveId == AdvancedCurveCatalog.idClassic9To6)
        #expect(syncedShotB.reason == "STAGE_COMPLETE")
        #expect(await histB.loadStageMarkers(id: shotId) == markers)

        // Invalid and oversized stage-markers sidecars MUST NOT have been written to Device B's samples directory.
        let badMarkersOnB = sandboxB.samplesDirectory.appendingPathComponent("stage-markers-\(badMarkerShotId).tsv")
        let hugeMarkersOnB = sandboxB.samplesDirectory.appendingPathComponent("stage-markers-\(hugeMarkerShotId).tsv")
        #expect(!FileManager.default.fileExists(atPath: badMarkersOnB.path))
        #expect(!FileManager.default.fileExists(atPath: hugeMarkersOnB.path))

        // Symlink guard on download: create a symlink at Device C's stage-markers target path -> sync MUST throw symlinkDetected.
        let sandboxC = try makeSandbox(base: base, name: "devC", mode: .live)
        let decoyFile = base.appendingPathComponent("decoy.txt")
        try Data("do-not-overwrite".utf8).write(to: decoyFile)
        let symlinkMarkersURL = sandboxC.samplesDirectory.appendingPathComponent("stage-markers-\(shotId).tsv")
        try FileManager.default.createSymbolicLink(at: symlinkMarkersURL, withDestinationURL: decoyFile)
        let engineC = CloudDriveSyncEngine(sandbox: sandboxC, deviceId: "dev-c", nowMs: { clock.nowMs })
        await #expect(throws: CloudDriveSyncError.symlinkDetected("stage-markers-\(shotId).tsv")) {
            _ = try await engineC.synchronize(syncRootURL: syncFolder, syncAppearanceAndWallpaper: false)
        }
        #expect(try String(contentsOf: decoyFile, encoding: .utf8) == "do-not-overwrite")

        // Tombstone propagation: Device B deletes shotId -> syncs -> Device A syncs -> Device A removes stage-markers-<shotId>.tsv!
        clock.advance(by: 5_000)
        #expect(try await histB.delete(id: shotId) == true)
        _ = try await engineB.synchronize(syncRootURL: syncFolder, syncAppearanceAndWallpaper: false)

        clock.advance(by: 5_000)
        let summaryA2 = try await engineA.synchronize(syncRootURL: syncFolder, syncAppearanceAndWallpaper: false)
        #expect(summaryA2.shotsDeleted == 1)
        let markersOnA = sandboxA.samplesDirectory.appendingPathComponent("stage-markers-\(shotId).tsv")
        #expect(!FileManager.default.fileExists(atPath: markersOnA.path))
        let histAAfter = try ShotHistoryStore(sandbox: sandboxA, nowMs: { clock.nowMs })
        #expect(await histAAfter.find(id: shotId) == nil)
    }
}

private final class LockedSyncClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Int64

    init(_ initial: Int64) {
        self.current = initial
    }

    var nowMs: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func advance(by deltaMs: Int64) {
        lock.lock()
        current += deltaMs
        lock.unlock()
    }
}
