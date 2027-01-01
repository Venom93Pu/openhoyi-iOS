import Foundation
import Testing
@testable import HoyiData
@testable import HoyiPresentation
@testable import HoyiProtocol
@testable import HoyiSession

@Suite("v0.10.0 Advanced Curves & Bean Menu Presentation Policies")
struct V010AdvancedCurvesAndBeanMenuPresentationTests {
    private func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value)
                || (0x3400...0x4DBF).contains(scalar.value)
                || (0x3000...0x303F).contains(scalar.value)
        }
    }

    private func makeAdvancedDocument(
        id: String = CustomCurveDocument.newId(),
        name: String = "Six Stage Mixed",
        category: String? = "浅烘",
        temperatureC: Int = 93,
        stages: [AdvancedCurveProfile.Stage]
    ) -> CustomCurveDocument {
        let profile = AdvancedCurveProfile(stages: stages, compensationHundredthsGram: 0)
        return CustomCurveDocument(
            id: id,
            name: name,
            temperatureC: temperatureC,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: (profile.hasFlow && !profile.hasPressure) ? .flow : .pressure,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: category,
            advancedProfile: profile
        )
    }

    private func makeSamplePoint(
        elapsedMs: Int64,
        pressureTenthsBar: Int = 85,
        machineFlowTenthsMlPerSecond: Int = 20,
        waterTenthsMl: Int = 40,
        temperatureHundredthsC: Int = 9_300,
        weightHundredthsGram: Int? = 1_500,
        scaleFlowHundredths: Int? = 140,
        brewing: Bool? = true,
        statusBits: Int? = 0x40,
        beverageHundredthsGram: Int? = nil,
        leverOpeningPercent: Int? = nil
    ) -> ShotPoint {
        ShotPoint(
            elapsedMs: elapsedMs,
            pressureTenthsBar: pressureTenthsBar,
            machineFlowTenthsMlPerSecond: machineFlowTenthsMlPerSecond,
            waterTenthsMl: waterTenthsMl,
            temperatureHundredthsC: temperatureHundredthsC,
            weightHundredthsGram: weightHundredthsGram,
            scaleFlowHundredths: scaleFlowHundredths,
            brewing: brewing,
            statusBits: statusBits,
            beverageHundredthsGram: beverageHundredthsGram,
            beverageSource: beverageHundredthsGram != nil ? .confirmed : nil,
            beverageSegmentId: beverageHundredthsGram != nil ? 0 : nil,
            brewCompensationTenthsC: nil,
            leverOpeningPercent: leverOpeningPercent
        )
    }

    // MARK: - 1. CurveLibraryFilterPolicy

    @Test("CurveCategoryFilter preserves canonical order, matches advanced curves without breaking roast filters, and excludes built-in presets from customOnly")
    func curveCategoryFilterAndCustomOnlySeparation() throws {
        #expect(CurveCategoryFilter.allCases == [
            .all,
            .advanced,
            .sequence,
            .dark,
            .medium,
            .light,
            .super,
        ])
        #expect(CurveCategoryFilter.allCases.map(\.rawValue) == [
            "all", "advanced", "sequence", "dark", "medium", "light", "super",
        ])

        let presetItems: [CurveLibraryItem] = AdvancedCurveCatalog.builtInDocuments().map { doc in
            CurveLibraryItem(
                id: doc.id,
                name: doc.name,
                category: doc.category ?? "中烘",
                details: "",
                controlProfile: nil,
                customDocument: doc
            )
        }
        #expect(presetItems.count == 4)
        #expect(presetItems.allSatisfy { $0.isBuiltInAdvancedPreset && $0.isAdvancedCurve })

        let userAdvancedDoc = makeAdvancedDocument(
            name: "My 6-Stage Light",
            category: "浅烘",
            stages: [
                .init(name: "Wet", action: .flow, targetTenths: 30, exitType: .water, exitValue: 180),
                .init(name: "Bloom", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 15),
                .init(name: "Ramp", action: .pressureFollow, targetTenths: 85, exitType: .weight, exitValue: 1200),
                .init(name: "Hold", action: .pressureConstant, targetTenths: 80, exitType: .weight, exitValue: 2600),
                .init(name: "Taper", action: .pressureConstant, targetTenths: 60, exitType: .weight, exitValue: 3500),
                .init(name: "Finish", action: .flow, targetTenths: 15, exitType: .weight, exitValue: 4200),
            ]
        )
        let userAdvancedItem = CurveLibraryItem(
            id: userAdvancedDoc.id,
            name: userAdvancedDoc.name,
            category: "浅烘",
            details: "",
            controlProfile: nil,
            customDocument: userAdvancedDoc
        )

        let traditionalCustomDoc = CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: "Classic Dark Draft",
            temperatureC: 91,
            targetHundredthsGram: 3200,
            controlMode: .pressure,
            stages: [.init(target: 90, waterTenthsMl: 450)],
            category: "深烘"
        )
        let traditionalCustomItem = CurveLibraryItem(
            id: traditionalCustomDoc.id,
            name: traditionalCustomDoc.name,
            category: "深烘",
            details: "",
            controlProfile: nil,
            customDocument: traditionalCustomDoc
        )

        let factoryCurve = FactoryCurve(
            id: "factory-v3-001",
            category: "dark",
            name: "Factory Dark",
            tips: "Rich body",
            iconPath: "",
            flowMl: 60,
            weightTenthsGram: 360,
            weightCompensationTenthsGram: 0,
            preinfusionSeconds: 0,
            temperatureC: 92,
            pressureLogic: false,
            variableFlowLogic: false,
            segmentCount: 1,
            targets: [90, 0, 0, 0],
            segmentFlowMl: [60, 0, 0, 0],
            firstDurationSeconds: 0
        )
        let factoryItem = CurveLibraryItem(
            id: factoryCurve.id,
            name: factoryCurve.name,
            category: "深烘",
            details: "",
            controlProfile: nil,
            factoryCurve: factoryCurve
        )

        let presetSeq = try #require(CurveSequenceCatalog.allPresets.first)
        let presetSeqItem = CurveLibraryItem(
            id: presetSeq.id,
            name: presetSeq.name,
            category: CurveSequenceStore.categoryKey,
            details: "",
            controlProfile: nil,
            sequenceDocument: presetSeq
        )

        let userSeq = CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "My V60",
            targetHundredthsGram: presetSeq.targetHundredthsGram,
            mode: presetSeq.mode,
            autoPour: presetSeq.autoPour,
            customGroup: presetSeq.customGroup,
            doseTenthsGram: presetSeq.doseTenthsGram,
            brewNote: presetSeq.brewNote
        )
        let userSeqItem = CurveLibraryItem(
            id: userSeq.id,
            name: userSeq.name,
            category: CurveSequenceStore.categoryKey,
            details: "",
            controlProfile: nil,
            sequenceDocument: userSeq
        )

        let allItems = presetItems + [userAdvancedItem, traditionalCustomItem, factoryItem, presetSeqItem, userSeqItem]

        // .advanced includes all 4 built-in advanced presets + user Schema 4 curve (5 total).
        let advancedAll = CurveLibraryFilterPolicy.filter(allItems, category: .advanced, customOnly: false)
        #expect(Set(advancedAll.map(\.id)) == Set(presetItems.map(\.id) + [userAdvancedItem.id]))

        // Roast-level categories still include advanced curves of that roast!
        let lightItems = CurveLibraryFilterPolicy.filter(allItems, category: .light, customOnly: false)
        #expect(Set(lightItems.map(\.id)) == Set([AdvancedCurveCatalog.idBlooming, userAdvancedItem.id]))

        let mediumItems = CurveLibraryFilterPolicy.filter(allItems, category: .medium, customOnly: false)
        #expect(Set(mediumItems.map(\.id)) == Set([AdvancedCurveCatalog.idClassic9To6, AdvancedCurveCatalog.idFlowAdaptive]))

        let superItems = CurveLibraryFilterPolicy.filter(allItems, category: .super, customOnly: false)
        #expect(Set(superItems.map(\.id)) == Set([AdvancedCurveCatalog.idTurbo]))

        // customOnly excludes ALL 4 built-in adv-preset-*, seq-preset-*, and factory items.
        let customAll = CurveLibraryFilterPolicy.filter(allItems, category: .all, customOnly: true)
        #expect(Set(customAll.map(\.id)) == Set([userAdvancedItem.id, traditionalCustomItem.id, userSeqItem.id]))

        // customOnly + .advanced keeps ONLY user Schema 4 curves.
        let customAdvanced = CurveLibraryFilterPolicy.filter(allItems, category: .advanced, customOnly: true)
        #expect(customAdvanced.map(\.id) == [userAdvancedItem.id])

        // Query search matches English preset name even on Chinese item metadata.
        let queried = CurveLibraryFilterPolicy.filter(allItems, category: .all, customOnly: false, query: "blooming")
        #expect(queried.map(\.id) == [AdvancedCurveCatalog.idBlooming])

        // Badges & bilingual summaries.
        #expect(CurveLibraryFilterPolicy.modeBadgeText(for: presetItems[0], language: .chinese) == "高级 · 预设")
        #expect(CurveLibraryFilterPolicy.modeBadgeText(for: presetItems[0], language: .english) == "Advanced · Preset")
        #expect(CurveLibraryFilterPolicy.modeBadgeText(for: userAdvancedItem, language: .chinese) == "高级 · 自定义")
        #expect(CurveLibraryFilterPolicy.modeBadgeText(for: userAdvancedItem, language: .english) == "Advanced · Custom")

        // 5+ stage bilingual summaries: English must have ZERO CJK characters.
        let zh6 = CurveLibraryFilterPolicy.rowSummary(for: userAdvancedDoc, language: .chinese)
        let en6 = CurveLibraryFilterPolicy.rowSummary(for: userAdvancedDoc, language: .english)
        #expect(zh6 == "93°C · 6 段 · 压/流 · 闷蒸 · 42 g")
        #expect(en6 == "93°C · 6 stages · P/F · Bloom · 42 g")
        #expect(!containsCJK(en6))

        // <= 4 stage blooming summary in English has zero CJK leakage.
        let bloomingDoc = try #require(presetItems.first { $0.id == AdvancedCurveCatalog.idBlooming }?.customDocument)
        let bloomingEn = CurveLibraryFilterPolicy.rowSummary(for: bloomingDoc, language: .english)
        #expect(bloomingEn.contains("Bloom 18s"))
        #expect(!containsCJK(bloomingEn))

        // Pure flow advanced mode label never includes "raw".
        let bloomingPresentation = CurveLibraryFilterPolicy.recipePresentation(for: bloomingDoc)
        #expect(bloomingPresentation.modeLabel(language: .chinese) == "流量模式")
        #expect(bloomingPresentation.modeLabel(language: .english) == "Flow mode")
        #expect(!bloomingPresentation.modeLabel(language: .english).lowercased().contains("raw"))

        // Stage detail lines distinguish intermediate Cut at vs final Stop at.
        let advProfile = try #require(userAdvancedDoc.advancedProfile)
        let detailLinesEn = CurveLibraryFilterPolicy.stageDetailLines(for: advProfile, language: .english)
        #expect(detailLinesEn.count == 6)
        #expect(detailLinesEn[2].contains("Cut at 12 g"))
        #expect(detailLinesEn[5].contains("Stop at 42 g"))
        #expect(detailLinesEn.allSatisfy { !containsCJK($0) })
    }

    // MARK: - 2. TodayBeanMenuPresentation & CardGrindRowVisibility

    @Test("TodayBeanMenuPresentation resolves 3-state CardGrindRowVisibility and bilingual source attribution")
    func todayBeanMenuThreeStateVisibilityAndAttribution() {
        // showCardGrind == false -> always .gone
        for hasGrind in [false, true] {
            for wide in [false, true] {
                for anyHas in [false, true] {
                    let vis = TodayBeanMenuPresentation.cardGrindRowVisibility(
                        showCardGrind: false,
                        hasGrind: hasGrind,
                        isWideHorizontalLayout: wide,
                        anyVisibleCardHasGrind: anyHas
                    )
                    #expect(vis == .gone)
                    #expect(!vis.reservesLayoutHeight)
                    #expect(vis.isAccessibilityHidden)
                }
            }
        }

        // hasGrind == true with showCardGrind == true -> always .visible
        for wide in [false, true] {
            let vis = TodayBeanMenuPresentation.cardGrindRowVisibility(
                showCardGrind: true,
                hasGrind: true,
                isWideHorizontalLayout: wide,
                anyVisibleCardHasGrind: true
            )
            #expect(vis == .visible)
            #expect(vis.reservesLayoutHeight)
            #expect(!vis.isAccessibilityHidden)
        }

        // Wide horizontal layout + any card has grind + this card lacks grind -> .invisiblePlaceholder (0pt alignment, a11y hidden)
        let placeholder = TodayBeanMenuPresentation.cardGrindRowVisibility(
            showCardGrind: true,
            hasGrind: false,
            isWideHorizontalLayout: true,
            anyVisibleCardHasGrind: true
        )
        #expect(placeholder == .invisiblePlaceholder)
        #expect(placeholder.reservesLayoutHeight == true)
        #expect(placeholder.isAccessibilityHidden == true)

        // Wide horizontal layout when NO card in the visible set has grind -> .gone
        let wideNoGrind = TodayBeanMenuPresentation.cardGrindRowVisibility(
            showCardGrind: true,
            hasGrind: false,
            isWideHorizontalLayout: true,
            anyVisibleCardHasGrind: false
        )
        #expect(wideNoGrind == .gone)

        // Phone portrait vertical list -> .gone even if sibling cards have grind
        let phonePortrait = TodayBeanMenuPresentation.cardGrindRowVisibility(
            showCardGrind: true,
            hasGrind: false,
            isWideHorizontalLayout: false,
            anyVisibleCardHasGrind: true
        )
        #expect(phonePortrait == .gone)

        // Exact bilingual attribution strings for all 4 BeanGrindRecommendation.Source variants
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .frequent(4), language: .chinese) == "近期常用 · 4次")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .frequent(4), language: .english) == "Often used · 4x")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .satisfied, language: .chinese) == "近期满意")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .satisfied, language: .english) == "Liked recently")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .recent, language: .chinese) == "上次记录")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .recent, language: .english) == "Last shot")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .initialReference, language: .chinese) == "参考刻度")
        #expect(TodayBeanMenuPresentation.sourceAttribution(for: .initialReference, language: .english) == "Reference")

        // Detail Reference Grind card stays visible regardless of front-card toggle
        let rec = BeanGrindRecommendation(displayText: "22 格", source: .frequent(3))
        #expect(TodayBeanMenuPresentation.shouldShowDetailReferenceGrindCard(recommendation: rec, latestNextAdjustment: nil))
        #expect(TodayBeanMenuPresentation.shouldShowDetailReferenceGrindCard(recommendation: nil, latestNextAdjustment: "细半格"))
        #expect(!TodayBeanMenuPresentation.shouldShowDetailReferenceGrindCard(recommendation: nil, latestNextAdjustment: "   "))
        #expect(TodayBeanMenuPresentation.formattedNextCupAdjustment("细半格", language: .chinese) == "下杯调整：细半格")
        #expect(TodayBeanMenuPresentation.formattedNextCupAdjustment("Finer 0.5", language: .english) == "Next cup: Finer 0.5")

        // VoiceOver fragment obeys showCardGrind
        #expect(TodayBeanMenuPresentation.cardAccessibilityGrindFragment(showCardGrind: false, recommendation: rec, language: .chinese) == nil)
        #expect(TodayBeanMenuPresentation.cardAccessibilityGrindFragment(showCardGrind: true, recommendation: rec, language: .chinese) == "研磨 22 格")
        #expect(TodayBeanMenuPresentation.cardAccessibilityGrindFragment(showCardGrind: true, recommendation: rec, language: .english) == "Grind 22 格")
    }

    // MARK: - 3. ExtractionIslandPolicy (9-Tier Priority Table)

    @Test("ExtractionIslandPolicy enforces 9-tier ranking with rank 3 CRIT scale-disconnect and rank 6 WARN scale-required while keeping 0pt standby")
    func extractionIslandNineTierPriorityAndStandbyInvariant() {
        #expect(ExtractionIslandPriority.allCases.count == 9)
        #expect(ExtractionIslandPriority.p1AdvancedScaleDisconnected.rank == 3)
        #expect(ExtractionIslandPriority.p2AdvancedScaleRequired.rank == 6)

        // Scenario step 1: scale-requiring advanced curve entered without scale -> P2 WARN (rank 6)
        let scaleRequiredEval = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                extracting: false,
                running: true,
                unconfirmedDoseBeanName: "Geisha",
                unconfirmedDoseAmountMg: 18_000,
                advancedScaleRequired: true
            )
        )
        #expect(scaleRequiredEval.primaryPill == .advancedScaleRequired)
        #expect(scaleRequiredEval.primaryPill?.priority == .p2AdvancedScaleRequired)
        #expect(scaleRequiredEval.primaryPill?.tone == .warn)
        #expect(scaleRequiredEval.primaryPill?.dismissible == false)
        #expect(scaleRequiredEval.items.map(\.priority) == [.p2AdvancedScaleRequired, .p3UnconfirmedDose])

        // Unknown write (rank 5) outranks scale required (rank 6)
        let unknownBeatsScaleReq = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                genericWriteUnknown: true,
                unknownKind: .generic,
                advancedScaleRequired: true
            )
        )
        #expect(unknownBeatsScaleReq.items.map(\.priority) == [.p2UnknownWrite, .p2AdvancedScaleRequired])

        // Scenario step 2: mid-shot scale disconnect -> P1 CRIT (rank 3, non-dismissible), beats startUnresponsive (4) & suppresses duplicate scaleRequired
        let disconnectedEval = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                extracting: true,
                running: true,
                startUnresponsive: true,
                advancedScaleDisconnected: true,
                advancedScaleRequired: true
            )
        )
        #expect(disconnectedEval.primaryPill == .advancedScaleDisconnected)
        #expect(disconnectedEval.primaryPill?.priority == .p1AdvancedScaleDisconnected)
        #expect(disconnectedEval.primaryPill?.tone == .crit)
        #expect(disconnectedEval.primaryPill?.dismissible == false)
        #expect(disconnectedEval.items.map(\.priority) == [.p1AdvancedScaleDisconnected, .p1StartUnresponsive])

        // Controller cannot collapse non-dismissible rank 3 CRIT alert
        var controller = ExtractionIslandController()
        let activeState = controller.update([.advancedScaleDisconnected])
        #expect(activeState.collapsed == false)
        let afterCollapseAttempt = controller.collapseTop()
        #expect(afterCollapseAttempt.collapsed == false)

        // Control unresponsive (rank 2) and critical alarm (rank 1) still outrank rank 3
        let topThree = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                running: true,
                alarmBits: 0x0400,
                controlUnresponsive: true,
                advancedScaleDisconnected: true
            )
        )
        #expect(topThree.items.map(\.priority) == [
            .p1CriticalAlarm,
            .p1ControlUnresponsive,
            .p1AdvancedScaleDisconnected,
        ])

        // Scenario step 3: switch back to normal curve in standby -> 0 items & 0pt height
        let standby = ExtractionIslandPolicy.evaluate(ExtractionIslandFacts(running: true))
        #expect(standby.items.isEmpty)
        #expect(standby.preferredHeightPt == 0)
        #expect(!standby.isVisible)

        // Observe-only suppresses both advanced scale notices
        let observeOnly = ExtractionIslandPolicy.evaluate(
            ExtractionIslandFacts(
                observeOnly: true,
                running: true,
                advancedScaleDisconnected: true,
                advancedScaleRequired: true
            )
        )
        #expect(observeOnly.items.isEmpty)
        #expect(observeOnly.preferredHeightPt == 0)
    }

    // MARK: - 4. BrewFeedbackPolicy (StopReason.stageComplete)

    @Test("BrewFeedbackCompletion allows StopReason.stageComplete and provides bilingual stop reason labels")
    func brewFeedbackAllowsStageCompleteWithBilingualLabels() {
        #expect(BrewFeedbackCompletion.allowed(
            observedEnd: true,
            coffeeState: .ready,
            alarmBits: 0,
            stopReason: .stageComplete
        ) == true)

        #expect(BrewFeedbackCompletion.allowed(
            observedEnd: false,
            coffeeState: .ready,
            alarmBits: 0,
            stopReason: .stageComplete
        ) == false)

        #expect(BrewFeedbackCompletion.allowed(
            observedEnd: true,
            coffeeState: .ready,
            alarmBits: 0x0001,
            stopReason: .stageComplete
        ) == false)

        #expect(BrewFeedbackCompletion.stopReasonLabel(.stageComplete, language: .chinese) == "曲线阶段完成")
        #expect(BrewFeedbackCompletion.stopReasonLabel(.stageComplete, language: .english) == "Profile stages complete")
        #expect(BrewFeedbackCompletion.stopReasonLabel(rawReason: "STAGE_COMPLETE", language: .chinese) == "曲线阶段完成")
        #expect(BrewFeedbackCompletion.stopReasonLabel(rawReason: "STAGE_COMPLETE", language: .english) == "Profile stages complete")
        #expect(BrewFeedbackCompletion.stopReasonLabel(rawReason: "UNKNOWN_REASON", language: .english) == nil)
    }

    // MARK: - 5. ComparisonProjection (ExtractionReference.alignMarkers)

    @Test("ExtractionReference.alignMarkers aligns to first brewing==true (fallback nil), filters <0, deduplicates, and sorts ascending")
    func extractionReferenceAlignMarkersBehavior() throws {
        let raw = [
            makeSamplePoint(elapsedMs: 400, brewing: false),
            makeSamplePoint(elapsedMs: 2_000, brewing: true),
            makeSamplePoint(elapsedMs: 8_000, brewing: true),
            makeSamplePoint(elapsedMs: 15_000, brewing: true),
        ]
        let aligned = ExtractionReference.alignMarkers(
            raw: raw,
            markersMs: [15_000, 1_500, 2_000, 8_000, 8_000, 4_500]
        )
        #expect(aligned == [0, 2_500, 6_000, 13_000])

        // Legacy samples with brewing == nil fall back to first nil sample
        let legacy = [
            makeSamplePoint(elapsedMs: 1_200, brewing: nil),
            makeSamplePoint(elapsedMs: 5_200, brewing: nil),
        ]
        #expect(ExtractionReference.alignMarkers(raw: legacy, markersMs: [800, 1_200, 4_200]) == [0, 3_000])

        // Preheat-only (all brewing == false) returns empty
        let preheatOnly = [
            makeSamplePoint(elapsedMs: 0, brewing: false),
            makeSamplePoint(elapsedMs: 1_000, brewing: false),
        ]
        #expect(ExtractionReference.alignMarkers(raw: preheatOnly, markersMs: [0, 500]).isEmpty)
        #expect(ExtractionReference.alignMarkers(raw: [], markersMs: [0, 500]).isEmpty)

        // Stage marker metadata alignment
        let stageMarkers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 2_000, summary: "2.0 bar"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 7_500, summary: "9.0 bar"),
            ShotStageMarker(stageNumber: 3, elapsedMs: 14_000, summary: "1.5 mL/s"),
        ]
        let alignedMeta = ExtractionReference.alignStageMarkers(raw: raw, markers: stageMarkers)
        #expect(alignedMeta.map(\.stageNumber) == [1, 2, 3])
        #expect(alignedMeta.map(\.elapsedMs) == [0, 5_500, 12_000])

        // ComparisonChartProjection carries Cup A & Cup B aligned stage markers
        let alignedTimeline = try ExtractionReference.align(raw)
        let data = try ComparisonChartProjection.build(
            points: alignedTimeline.points,
            reference: alignedTimeline.points,
            stageMarkersMs: [0, 6_000],
            referenceStageMarkersMs: [0, 5_000, 11_000]
        )
        #expect(data.stageMarkersMs == [0, 6_000])
        #expect(data.referenceStageMarkersMs == [0, 5_000, 11_000])
    }

    // MARK: - 6. ShareWorkbenchModels (6+3 Safe Extended CSV & Stage Pills)

    @Test("ShotCsvExporter preserves original 6 columns and conditionally appends beverage_weight_g, stage, and lever_opening_pct")
    func shotCsvSixPlusThreeExtendedColumns() {
        let basePoints = [
            makeSamplePoint(elapsedMs: 0, pressureTenthsBar: 20, machineFlowTenthsMlPerSecond: 15, weightHundredthsGram: 0, scaleFlowHundredths: 0, brewing: true),
            makeSamplePoint(elapsedMs: 5_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, weightHundredthsGram: 1_200, scaleFlowHundredths: 180, brewing: true),
            makeSamplePoint(elapsedMs: 12_000, pressureTenthsBar: 60, machineFlowTenthsMlPerSecond: 15, weightHundredthsGram: 3_600, scaleFlowHundredths: 140, brewing: true),
        ]

        // Pure 6 columns
        let sixCol = ShotCsvExporter.formatCSV(basePoints)
        #expect(sixCol.split(separator: "\n").first == "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c")

        // OpenSpec Scenario: beverage_weight_g + stage without lever -> exact 8 columns
        let bevPoints = [
            makeSamplePoint(elapsedMs: 0, pressureTenthsBar: 20, machineFlowTenthsMlPerSecond: 15, weightHundredthsGram: 10_000, scaleFlowHundredths: 0, brewing: true, beverageHundredthsGram: 0),
            makeSamplePoint(elapsedMs: 4_000, pressureTenthsBar: 20, machineFlowTenthsMlPerSecond: 15, weightHundredthsGram: 10_150, scaleFlowHundredths: 50, brewing: true, beverageHundredthsGram: 150),
            makeSamplePoint(elapsedMs: 10_000, pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 20, weightHundredthsGram: 12_500, scaleFlowHundredths: 210, brewing: true, beverageHundredthsGram: 2_500),
        ]
        let markers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 1_000, summary: "2.0 bar"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 5_000, summary: "9.0 bar"),
        ]
        let eightCol = ShotCsvExporter.formatCSV(bevPoints, stageMarkers: markers)
        let eightLines = eightCol.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(eightLines == [
            "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c,beverage_weight_g,stage",
            "0.00,2.00,1.50,100.00,0.00,93.0,0.00,",
            "4.00,2.00,1.50,101.50,0.50,93.0,1.50,1",
            "10.00,9.00,2.00,125.00,2.10,93.0,25.00,2",
            "",
        ])

        // All 3 extended columns -> exact 9 columns
        let fullPoints = [
            makeSamplePoint(elapsedMs: 1_000, brewing: true, beverageHundredthsGram: 120, leverOpeningPercent: 45),
            makeSamplePoint(elapsedMs: 6_000, brewing: false, statusBits: 0x00, beverageHundredthsGram: 3_600, leverOpeningPercent: 0),
        ]
        let nineCol = ShotCsvExporter.formatCSV(fullPoints, stageMarkers: markers)
        let nineLines = nineCol.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(nineLines[0] == "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c,beverage_weight_g,stage,lever_opening_pct")
        #expect(nineLines[1].hasSuffix(",1.20,1,45"))
        #expect(nineLines[2].hasSuffix(",36.00,2,"))

        // Lever-only (7 columns)
        let leverOnlyPoints = [
            makeSamplePoint(elapsedMs: 1_000, brewing: true, leverOpeningPercent: 80),
        ]
        let leverOnly = ShotCsvExporter.formatCSV(leverOnlyPoints)
        #expect(leverOnly.split(separator: "\n").first == "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c,lever_opening_pct")

        // Stage-only (7 columns)
        let stageOnly = ShotCsvExporter.formatCSV(basePoints, stageMarkers: markers)
        #expect(stageOnly.split(separator: "\n").first == "elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c,stage")

        // Stage pill non-overlap layout skips colliding pills within 6pt gap
        let denseMarkers = [
            ShotStageMarker(stageNumber: 1, elapsedMs: 0, summary: "s1"),
            ShotStageMarker(stageNumber: 2, elapsedMs: 400, summary: "s2"), // collides with #1
            ShotStageMarker(stageNumber: 3, elapsedMs: 10_000, summary: "s3"),
        ]
        let placements = ShotStagePillLayout.place(
            markers: denseMarkers,
            plotLeft: 0,
            plotRight: 200,
            timeStartMs: 0,
            timeEndMs: 20_000,
            pillWidthPt: 24,
            minGapPt: 6
        )
        #expect(placements.map(\.stageNumber) == [1, 3])
        #expect(placements.map(\.label) == ["#1", "#3"])
    }

    // MARK: - 7. CurveStageSplinePlanner (Schema 4 1–20 Stages)

    @Test("CurveStageSplinePlanner plots Schema 4 1–20 stage profiles with pressure follow, bloom zero-flow baseline, dual axes, and cut annotations")
    func curveStageSplinePlannerSupportsSchema4UpTo20Stages() throws {
        // 1) Built-in Blooming preset (Flow + Bloom, zero Pressure): NOT hybrid, bloom sits on zero baseline.
        let bloomingSpec = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming))
        let bloomingDoc = try AdvancedCurveCatalog.toDocument(bloomingSpec, localeIsZh: false)
        let bloomingSegments = CurveStageSplinePlanner.stages(from: bloomingDoc)
        #expect(bloomingSegments.count == 4)
        #expect(bloomingSegments[0].visualKind == .flow)
        #expect(bloomingSegments[1].visualKind == .bloom)
        #expect(bloomingSegments[1].normalizedY == 0.0)
        #expect(bloomingSegments[1].visualKind.isDashed == true)
        #expect(bloomingSegments[1].exitAnnotation?.compactLabel == "18s")
        #expect(bloomingSegments[3].exitAnnotation?.compactLabel == "45g")
        #expect(bloomingSegments[3].exitAnnotation?.isFinalStage == true)

        let bloomingPlan = CurveStageSplinePlanner.plan(
            stages: bloomingSegments,
            plotMinX: 40,
            plotWidth: 260,
            plotMinY: 12,
            plotHeight: 100
        )
        #expect(bloomingPlan.hasFlow == true)
        #expect(bloomingPlan.hasBloom == true)
        #expect(bloomingPlan.hasPressure == false)
        #expect(bloomingPlan.isHybrid == false)
        #expect(bloomingPlan.runs.map(\.visualKind) == [.flow, .bloom, .flow])
        #expect(bloomingPlan.bridges.count == 2)
        // Bloom run sits cleanly along plotMaxY (12 + 100 = 112)
        let bloomCubic = try #require(bloomingPlan.runs[1].cubics.first)
        #expect(abs(bloomCubic.start.y - 112.0) < 1e-9)
        #expect(abs(bloomCubic.end.y - 112.0) < 1e-9)

        // 2) Built-in Flow-Adaptive preset (flow -> pressureFollow -> flow): hybrid dual-axis with dashed follow run.
        let flowAdaptiveSpec = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idFlowAdaptive))
        let flowAdaptiveSegments = CurveStageSplinePlanner.stages(from: flowAdaptiveSpec.profile)
        let flowAdaptivePlan = CurveStageSplinePlanner.plan(
            stages: flowAdaptiveSegments,
            plotMinX: 40,
            plotWidth: 260,
            plotMinY: 12,
            plotHeight: 100
        )
        #expect(flowAdaptivePlan.isHybrid == true)
        #expect(flowAdaptivePlan.hasPressure == true)
        #expect(flowAdaptivePlan.hasFlow == true)
        #expect(!flowAdaptivePlan.hasBloom)
        #expect(flowAdaptivePlan.runs.map(\.visualKind) == [.flow, .pressureFollow, .flow])
        #expect(flowAdaptivePlan.runs[1].visualKind.isDashed == true)
        #expect(flowAdaptivePlan.bridges.count == 2)

        // 3) Maximum 20-stage Schema 4 document: all 20 stages survive (NOT truncated to 4 legacy summary stages).
        var twentyStages: [AdvancedCurveProfile.Stage] = []
        var weightHg = 200
        for idx in 0..<20 {
            let mod = idx % 4
            if mod == 0 {
                twentyStages.append(.init(name: "P\(idx + 1)", action: .pressureConstant, targetTenths: 80, exitType: .weight, exitValue: weightHg))
                weightHg += 200
            } else if mod == 1 {
                twentyStages.append(.init(name: "PF\(idx + 1)", action: .pressureFollow, targetTenths: 65, exitType: .water, exitValue: 150))
            } else if mod == 2 {
                twentyStages.append(.init(name: "B\(idx + 1)", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 5))
            } else {
                twentyStages.append(.init(name: "F\(idx + 1)", action: .flow, targetTenths: 22, exitType: .weight, exitValue: weightHg))
                weightHg += 200
            }
        }
        let twentyDoc = makeAdvancedDocument(name: "Max 20 Stages", stages: twentyStages)
        #expect(twentyDoc.stages.count == 4) // legacy summary stays 4
        let plotted20 = CurveStageSplinePlanner.stages(from: twentyDoc)
        #expect(plotted20.count == 20)
        #expect(abs(plotted20.first!.startX - 0.0) < 1e-12)
        #expect(abs(plotted20.last!.endX - 1.0) < 1e-12)

        let plan20 = CurveStageSplinePlanner.plan(
            stages: plotted20,
            plotMinX: 40,
            plotWidth: 320,
            plotMinY: 16,
            plotHeight: 120
        )
        #expect(plan20.isHybrid == true)
        #expect(plan20.hasBloom == true)
        #expect(plan20.stageBoundaries.count == 20)
        #expect(plan20.runs.allSatisfy { run in
            run.cubics.allSatisfy { $0.start.x.isFinite && $0.start.y.isFinite && $0.end.x.isFinite && $0.end.y.isFinite }
        })

        // Every stage 0...19 is tappable via its midpoint normalized X
        for idx in 0..<20 {
            let midX = (plotted20[idx].startX + plotted20[idx].endX) * 0.5
            #expect(CurveStageSplinePlanner.stageIndex(atNormalizedX: midX, in: plotted20) == idx)
        }
    }

    // MARK: - 8. RecoveryPresentationPolicy (HomeTopBannerLayout)

    @Test("HomeTopBannerLayout reserves 124pt (96+16+12) on wide landscape and 0pt on phone portrait / compact landscape")
    func homeTopBannerLayoutV010Clearance() {
        #expect(HomeTopBannerLayout.todayMenuWidthPt == 96)
        #expect(HomeTopBannerLayout.todayMenuEndMarginPt == 16)
        #expect(HomeTopBannerLayout.todayMenuBreathingGapPt == 12)
        #expect(HomeTopBannerLayout.topOverlayReservedEndPt == 124)

        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 22) == 102)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 12) == 112)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: false, pageSidePt: 124) == 0)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: true, isCompactLandscape: false, pageSidePt: 22) == 0)
        #expect(HomeTopBannerLayout.topOverlayEndMarginPt(isPhonePortrait: false, isCompactLandscape: true, pageSidePt: 12) == 0)
    }

    // MARK: - 9. HoyiLocalization (HoyiV010Strings Clean Copy Audit)

    @Test("HoyiV010Strings provides complete bilingual zh/en copy with zero debug terms, placeholders, RUM, or printer text")
    func v010LocalizationStringsAudit() {
        let forbiddenExactTokens = [
            "OBSERVE",
            "TARGET",
            "待验证",
            "TODO",
            "TBD",
            "小票",
            "打印机",
            "硕方",
        ]
        let forbiddenCaseInsensitiveTokens = [
            "TDEM",
            "printer",
            "receipt",
        ]

        let catalog = HoyiLocalizationCatalog(entries: [:])
        #expect(!HoyiV010Strings.builtInEntries.isEmpty)

        for (key, pair) in HoyiV010Strings.builtInEntries {
            let zh = pair[AppLanguage.chinese.rawValue] ?? ""
            let en = pair[AppLanguage.english.rawValue] ?? ""
            #expect(!zh.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty zh for \(key)")
            #expect(!en.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Empty en for \(key)")
            #expect(!containsCJK(en), "Unexpected CJK characters in English string for \(key): \(en)")

            for token in forbiddenExactTokens {
                #expect(!zh.contains(token), "Forbidden token '\(token)' in zh for \(key)")
                #expect(!en.contains(token), "Forbidden token '\(token)' in en for \(key)")
            }
            for token in forbiddenCaseInsensitiveTokens {
                #expect(!zh.localizedCaseInsensitiveContains(token), "Forbidden token '\(token)' in zh for \(key)")
                #expect(!en.localizedCaseInsensitiveContains(token), "Forbidden token '\(token)' in en for \(key)")
            }

            // Catalog falls back transparently to HoyiV010Strings
            #expect(catalog.string(forKey: key, language: .chinese) == zh)
            #expect(catalog.string(forKey: key, language: .english) == en)
        }
    }
}
