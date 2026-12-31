import Foundation
import HoyiProtocol
import Testing

@Suite("CurveSemanticProfile Tests")
struct CurveSemanticProfileTests {
    // MARK: - Helpers

    private func assertWireSafe(_ document: CustomCurveDocument) throws {
        try document.validate()

        for scaleConnected in [false, true] {
            let profile = try #require(
                CustomCurveAdapter.profile(document, scaleConnected: scaleConnected, slot: 7),
                "Expected CustomCurveAdapter to accept compiled document (scaleConnected=\(scaleConnected))"
            )
            #expect(
                CustomCurveStartPolicy.permits(profile.parameters),
                "Expected CustomCurveStartPolicy.permits == true (scaleConnected=\(scaleConnected))"
            )
            let command = try CoffeeCommands.start(profile.parameters)
            let auth = OutboundWritePolicy.authorizeCoffeeWrite(command.frame)
            #expect(
                auth.isAllowed,
                "Expected OutboundWritePolicy to allow start frame (scaleConnected=\(scaleConnected)): \(auth)"
            )
        }
    }

    // MARK: - 4 Built-In Styles & Boundary Compilation

    @Test("All 4 built-in styles compile to valid 3-4 stage Schema 3 curves passing adapter & OutboundWritePolicy")
    func allFourDefaultStylesCompileWireValid() throws {
        for style in CurveSemanticStyle.allCases {
            let doc = CurveSemanticProfile.compile(
                style.defaultParameters,
                name: style.defaultCurveName(zh: true),
                category: style.defaultCategory
            )
            #expect(doc.configuration != nil)
            #expect(doc.stages.count == style.stageCount)
            #expect(doc.controlMode == (style.usesFlowControl ? .flow : .pressure))
            #expect(doc.assignedWaterTenthsMl / 10 == style.defaultParameters.totalWaterLimitMl)
            try assertWireSafe(doc)
        }
    }

    @Test("Extreme min/max and out-of-range semantic parameters clamp safely and remain wire-valid")
    func extremeAndOutOfRangeParametersClampWireValid() throws {
        let extremeCases: [(preSec: Int, preInt: Int, peak: Int, decline: Int, temp: Int, weight: Int, water: Int)] = [
            (0, 0, 0, 0, 50, -100, 1),          // far below minimums
            (0, 10, 15, 0, 75, 0, 20),          // exact lower bounds
            (127, 45, 120, 60, 105, 2000, 800), // exact upper bounds
            (999, 500, 500, 100, 150, 9999, 5000), // far above maximums
            (15, 25, 30, 60, 90, 50, 24),       // steep tail decline on low peak -> floor >= 1.0
        ]

        for style in CurveSemanticStyle.allCases {
            for c in extremeCases {
                let raw = CurveSemanticParameters(
                    style: style,
                    preinfusionSeconds: c.preSec,
                    preinfusionIntensityTenths: c.preInt,
                    mainPeakTargetTenths: c.peak,
                    tailDeclinePercent: c.decline,
                    temperatureC: c.temp,
                    targetWeightTenthsG: c.weight,
                    totalWaterLimitMl: c.water
                )
                let doc = CurveSemanticProfile.compile(
                    raw,
                    id: "not-a-valid-id",
                    name: "   ",
                    category: "unsupported-cat",
                    compensationHundredthsGram: 5000
                )
                #expect(doc.id.hasPrefix("draft-"))
                #expect(!doc.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(doc.category == nil)
                #expect((3...4).contains(doc.stages.count))
                try assertWireSafe(doc)
            }
        }
    }

    @Test("Lever decline produces monotonic 4-stage pressure descent after preinfusion")
    func leverDeclineProducesMonotonicFourStages() throws {
        let params = CurveSemanticStyle.leverDecline.defaultParameters
        let doc = CurveSemanticProfile.compile(params, name: "拉杆测试")
        #expect(doc.stages.count == 4)
        #expect(doc.stages[0].target == 25)
        #expect(doc.stages[1].target == 90)
        #expect(doc.stages[2].target < doc.stages[1].target)
        #expect(doc.stages[3].target < doc.stages[2].target)
        #expect(doc.stages[3].target >= 10)
        try assertWireSafe(doc)
    }

    @Test("Powder-to-liquid ratio linkage updates target weight and protects water budget")
    func brewRatioLinkageComputesTargetWeightAndWaterBudget() throws {
        let base = CurveSemanticStyle.classicNineBar.defaultParameters
        let linked = base.applyingBrewRatio(doseTenthsG: 180, ratioTenths: 25)
        #expect(linked.doseTenthsG == 180)
        #expect(linked.brewRatioTenths == 25)
        #expect(linked.targetWeightTenthsG == 450)
        #expect(linked.totalWaterLimitMl >= 81)

        let lungo = base.applyingBrewRatio(doseTenthsG: 200, ratioTenths: 45)
        #expect(lungo.targetWeightTenthsG == 900)
        #expect(lungo.totalWaterLimitMl >= 130)

        let doc = CurveSemanticProfile.compile(linked, name: "粉液比联动")
        #expect(doc.targetHundredthsGram == 4_500)
        try assertWireSafe(doc)
    }

    // MARK: - Reverse Extraction (Lossless vs Approximate)

    @Test("Compiled semantic curves round-trip losslessly with isApproximate == false")
    func compiledCurvesRoundTripLosslessly() throws {
        for style in CurveSemanticStyle.allCases {
            var params = style.defaultParameters
            params.temperatureC = 94
            params.preinfusionSeconds = 8
            params.totalWaterLimitMl = 90
            let compiled = CurveSemanticProfile.compile(
                params,
                name: "无损往返-\(style.rawValue)",
                category: style.defaultCategory
            )
            let extracted = CurveSemanticProfile.extract(from: compiled)
            #expect(!extracted.isApproximate, "Expected lossless round-trip for \(style), got reasons: \(extracted.reasons)")
            #expect(extracted.reasons.isEmpty)

            let recompiled = CurveSemanticProfile.compile(
                extracted.parameters,
                id: compiled.id,
                name: compiled.name,
                category: compiled.category,
                compensationHundredthsGram: compiled.configuration?.compensationHundredthsGram ?? 0
            )
            #expect(recompiled == compiled)
        }
    }

    @Test("Arbitrary AI draft and non-semantic curves honestly flag isApproximate == true without altering original")
    func nonSemanticCurvesReportApproximateAndStayIntact() throws {
        // 1. Typical AI draft with custom non-proportional water splits (15/25/15 mL)
        let aiDraft = CustomCurveDocument(
            id: CurveSemanticProfile.newDraftId(),
            name: "AI 柔和变压 8.5bar",
            temperatureC: 93,
            targetHundredthsGram: 3_600,
            controlMode: .pressure,
            stages: [
                .init(target: 30, waterTenthsMl: 150),
                .init(target: 85, waterTenthsMl: 250),
                .init(target: 60, waterTenthsMl: 150),
            ],
            totalWaterLimitMl: 55,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: false,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 4,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 200,
                inactiveStages: [.init(target: 0, waterTenthsMl: 0)]
            )
        )
        let beforeFingerprint = try CustomCurveFingerprint.of(aiDraft)
        let aiExtract = CurveSemanticProfile.extract(from: aiDraft)
        #expect(aiExtract.isApproximate)
        #expect(aiExtract.reasons.contains(.customStageGeometry))
        #expect(try CustomCurveFingerprint.of(aiDraft) == beforeFingerprint)

        // 2. Legacy Schema 1 pressure curve (configuration == nil)
        let legacy = CustomCurveDocument(
            id: CurveSemanticProfile.newDraftId(),
            name: "经典两段",
            temperatureC: 92,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [
                .init(target: 30, waterTenthsMl: 200),
                .init(target: 90, waterTenthsMl: 500),
            ]
        )
        let legacyExtract = CurveSemanticProfile.extract(from: legacy)
        #expect(legacyExtract.isApproximate)
        #expect(legacyExtract.reasons.contains(.legacyPressureSchema))
        #expect(legacyExtract.reasons.contains(.stageCountDiffers))

        // 3. Hybrid pressure-then-flow curve with advanced hardware flags
        let hybrid = CustomCurveDocument(
            id: CurveSemanticProfile.newDraftId(),
            name: "混合曲线",
            temperatureC: 94,
            targetHundredthsGram: 4_000,
            controlMode: .flow,
            stages: [
                .init(target: 30, waterTenthsMl: 200),
                .init(target: 45, waterTenthsMl: 450),
                .init(target: 30, waterTenthsMl: 250),
            ],
            totalWaterLimitMl: 90,
            configuration: .init(
                pressureLogic: true,
                variableFlowLogic: true,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 5,
                firstDurationSeconds: 10,
                compensationHundredthsGram: 0,
                inactiveStages: [.init(target: 0, waterTenthsMl: 0)]
            )
        )
        let hybridExtract = CurveSemanticProfile.extract(from: hybrid)
        #expect(hybridExtract.isApproximate)
        #expect(hybridExtract.reasons.contains(.advancedHardwareFlags))
    }

    // MARK: - Stage-to-Section Bidirectional Mapping

    @Test("Stage indices and semantic sections map accurately across 1..4 stages")
    func stageSectionMappingCoversAllStageCounts() {
        // 3-stage styles
        #expect(CurveSemanticProfile.stageIndices(for: .preinfusion, style: .classicNineBar) == [0])
        #expect(CurveSemanticProfile.stageIndices(for: .mainExtraction, style: .classicNineBar) == [1])
        #expect(CurveSemanticProfile.stageIndices(for: .tailDecline, style: .classicNineBar) == [2])
        #expect(CurveSemanticProfile.stageIndices(for: .temperatureAndYield, style: .classicNineBar).isEmpty)

        // 4-stage lever decline maps both declining stages [2, 3] to tailDecline
        #expect(CurveSemanticProfile.stageIndices(for: .preinfusion, style: .leverDecline) == [0])
        #expect(CurveSemanticProfile.stageIndices(for: .mainExtraction, style: .leverDecline) == [1])
        #expect(CurveSemanticProfile.stageIndices(for: .tailDecline, style: .leverDecline) == [2, 3])

        // Reverse tap mapping
        #expect(CurveSemanticProfile.semanticSection(forStageIndex: 0, stageCount: 4) == .preinfusion)
        #expect(CurveSemanticProfile.semanticSection(forStageIndex: 1, stageCount: 4) == .mainExtraction)
        #expect(CurveSemanticProfile.semanticSection(forStageIndex: 2, stageCount: 4) == .tailDecline)
        #expect(CurveSemanticProfile.semanticSection(forStageIndex: 3, stageCount: 4) == .tailDecline)
        #expect(CurveSemanticProfile.semanticSection(forStageIndex: 0, stageCount: 1) == .mainExtraction)
    }
}
