import CryptoKit
import Foundation
import Testing
@testable import HoyiProtocol

@Suite("v0.10.0 Advanced Curves Protocol, Mapper, Schema 4 & Share v3")
struct AdvancedCurvesProtocolAndShareV3Tests {

    // MARK: - Fixtures

    private static let fixedDraftId = "draft-11111111-2222-3333-8444-555555555555"

    private func makeAdvancedDocument(
        id: String = fixedDraftId,
        name: String,
        profile: AdvancedCurveProfile,
        temperatureC: Int = 93,
        category: String? = "中烘"
    ) throws -> CustomCurveDocument {
        let doc = CustomCurveDocument(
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
        try doc.validate()
        return doc
    }

    private func makeSixStageMixedBloomProfile() -> AdvancedCurveProfile {
        AdvancedCurveProfile(
            stages: [
                .init(name: "快润粉", action: .flow, targetTenths: 28, exitType: .water, exitValue: 180),
                .init(name: "长闷蒸", action: .bloom, targetTenths: 0, exitType: .time, exitValue: 15),
                .init(name: "跟随建压", action: .pressureFollow, targetTenths: 85, exitType: .weight, exitValue: 1200, safetyTimeoutSeconds: 32, safetyWaterMl: 75),
                .init(name: "恒压中段", action: .pressureConstant, targetTenths: 70, exitType: .weight, exitValue: 2600),
                .init(name: "定流降压", action: .flow, targetTenths: 18, exitType: .weight, exitValue: 3500, safetyTimeoutSeconds: 25),
                .init(name: "轻柔收尾", action: .flow, targetTenths: 12, exitType: .weight, exitValue: 4200, safetyWaterMl: 60),
            ],
            compensationHundredthsGram: -150
        )
    }

    private func makeTwentyStageProfile() -> AdvancedCurveProfile {
        let stages: [AdvancedCurveProfile.Stage] = (0..<AdvancedCurveProfile.maxStages).map { idx in
            if idx == 1 {
                return .init(
                    name: "Bloom",
                    action: .bloom,
                    targetTenths: 0,
                    exitType: .time,
                    exitValue: 4
                )
            } else if idx % 2 == 0 {
                return .init(
                    name: "P\(idx + 1)",
                    action: idx % 4 == 0 ? .pressureConstant : .pressureFollow,
                    targetTenths: min(max(40 + (idx % 6) * 10, 10), 120),
                    exitType: .weight,
                    exitValue: (idx + 1) * 200
                )
            } else {
                return .init(
                    name: "F\(idx + 1)",
                    action: .flow,
                    targetTenths: min(max(15 + (idx % 4) * 5, 10), 100),
                    exitType: .weight,
                    exitValue: (idx + 1) * 200
                )
            }
        }
        return AdvancedCurveProfile(stages: stages, compensationHundredthsGram: 80)
    }

    private func makeFramedSharePayload(body: [UInt8], corruptCRC: Bool = false) -> String {
        var frame = body
        var crc = CurveShareCodec.crc16(body)
        if corruptCRC {
            crc ^= 0x00FF
        }
        frame.append(UInt8((crc >> 8) & 0xFF))
        frame.append(UInt8(crc & 0xFF))
        return CurveShareCodec.encodeBase64UrlNoPadding(frame)
    }

    // MARK: - 1. HotSwitchFrameBuilder & HotSwitchFramePolicy

    @Test("HotSwitchFrameBuilder emits exact 20-byte 0x02 wire frames and passes all safety gates")
    func hotSwitchFrameBuilderExactWireBytesAndGates() throws {
        let fw114 = CoffeeFirmware(major: 1, minor: 1, patch: 4)

        // PRESSURE_CONSTANT(90, 93, 80)
        let constant = try HotSwitchFrameBuilder.build(
            mode: .pressureConstant,
            targetTenths: 90,
            temperatureC: 93,
            remainingSafetyWaterMl: 80
        )
        #expect(constant.slot == 7)
        #expect(!constant.pressureLogic)
        #expect(!constant.variableFlowLogic)
        #expect(constant.segmentCount == 2)
        #expect(constant.temperatureC == 93)
        #expect(constant.maximumWaterMl == 80)
        #expect(!constant.firstSegmentFlowMode)
        #expect(constant.preinfusionSeconds == 0)
        #expect(constant.target1 == 90 && constant.target2 == 90 && constant.target3 == 0 && constant.target4 == 0)
        #expect(constant.firstFlowTenths == 800 && constant.secondFlowTenths == 800)
        #expect(constant.firstDurationSeconds == 254)
        #expect(constant.thirdFlowTenths == 0 && constant.fourthFlowTenths == 0)
        #expect(HotSwitchFramePolicy.permits(constant))
        #expect(CustomCurveStartPolicy.permits(constant))
        #expect(CustomCurveFirmwarePolicy.permits(constant, firmware: fw114))

        let constantCmd = try CoffeeCommands.start(constant)
        #expect(constantCmd.frame.count == 20)
        #expect(constantCmd.frame.bytes[0] == 0x02)
        #expect(constantCmd.frame.bytes[1] == 0x17) // (2 << 3) | 7
        #expect(constantCmd.frame.bytes[2] == 93)
        #expect(ByteFrame.u16BE(constantCmd.frame.bytes, at: 3) == 80)
        #expect(constantCmd.frame.bytes[5] == 0x00)
        #expect(constantCmd.frame.bytes[6] == 90 && constantCmd.frame.bytes[7] == 90)
        #expect(constantCmd.frame.bytes[8] == 0 && constantCmd.frame.bytes[9] == 0)
        #expect(ByteFrame.u16BE(constantCmd.frame.bytes, at: 10) == 800)
        #expect(constantCmd.frame.bytes[12] == 254)
        #expect(ByteFrame.u16BE(constantCmd.frame.bytes, at: 13) == 800)
        #expect(ByteFrame.u16BE(constantCmd.frame.bytes, at: 15) == 0)
        #expect(ByteFrame.u16BE(constantCmd.frame.bytes, at: 17) == 0)
        #expect(constantCmd.frame.bytes[19] == ByteFrame.xorChecksum(constantCmd.frame.bytes[0..<19]))
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(constantCmd.frame) == .allowed(sensitive: false))

        // PRESSURE_FOLLOW(60, 93, 45)
        let follow = try HotSwitchFrameBuilder.build(
            mode: .pressureFollow,
            targetTenths: 60,
            temperatureC: 93,
            remainingSafetyWaterMl: 45
        )
        #expect(follow.pressureLogic && !follow.variableFlowLogic)
        #expect(follow.firstDurationSeconds == 254 && follow.target1 == 60 && follow.target2 == 60)
        #expect(follow.firstFlowTenths == 450 && follow.secondFlowTenths == 450)
        #expect(HotSwitchFramePolicy.permits(follow))
        #expect(CustomCurveFirmwarePolicy.permits(follow, firmware: fw114))
        #expect(!CustomCurveFirmwarePolicy.permits(follow, firmware: nil))
        let followCmd = try CoffeeCommands.start(follow)
        #expect(followCmd.frame.bytes[1] == 0x97) // 0x80 | (2 << 3) | 7
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(followCmd.frame) == .allowed(sensitive: false))

        // FLOW(20, 94, 60)
        let flow = try HotSwitchFrameBuilder.build(
            mode: .flow,
            targetTenths: 20,
            temperatureC: 94,
            remainingSafetyWaterMl: 60
        )
        #expect(!flow.pressureLogic && flow.variableFlowLogic && flow.firstSegmentFlowMode)
        #expect(flow.segmentCount == 2 && flow.firstDurationSeconds == 254)
        #expect(flow.target1 == 20 && flow.target2 == 20)
        #expect(flow.firstFlowTenths == 600 && flow.secondFlowTenths == 600)
        #expect(HotSwitchFramePolicy.permits(flow))
        #expect(CustomCurveStartPolicy.permits(flow))
        #expect(CustomCurveFirmwarePolicy.permits(flow, firmware: fw114))
        let flowCmd = try CoffeeCommands.start(flow)
        #expect(flowCmd.frame.bytes[1] == 0x57) // 0x40 | (2 << 3) | 7
        #expect(flowCmd.frame.bytes[5] == 0x80) // firstSegmentFlowMode=true, preinfusion=0
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(flowCmd.frame) == .allowed(sensitive: false))

        // BLOOM(0, 94, 50, bloomSeconds: 18 -> wireBloom = 21)
        let bloom = try HotSwitchFrameBuilder.build(
            mode: .bloom,
            targetTenths: 0,
            temperatureC: 94,
            remainingSafetyWaterMl: 50,
            bloomSeconds: 18
        )
        #expect(!bloom.pressureLogic && !bloom.variableFlowLogic && !bloom.firstSegmentFlowMode)
        #expect(bloom.segmentCount == 2 && bloom.slot == 7)
        #expect(bloom.preinfusionSeconds == 21)
        #expect(bloom.target1 == 5 && bloom.target2 == 10 && bloom.target3 == 0 && bloom.target4 == 0)
        #expect(bloom.firstFlowTenths == 10 && bloom.firstDurationSeconds == 0)
        #expect(bloom.secondFlowTenths == 500)
        #expect(HotSwitchFramePolicy.permits(bloom))
        #expect(CustomCurveStartPolicy.permits(bloom))
        let bloomCmd = try CoffeeCommands.start(bloom)
        #expect(bloomCmd.frame.bytes[1] == 0x17)
        #expect(bloomCmd.frame.bytes[5] == 21)
        #expect(OutboundWritePolicy.authorizeCoffeeWrite(bloomCmd.frame) == .allowed(sensitive: false))

        // Bloom upper boundary clamping
        let longBloom = try HotSwitchFrameBuilder.build(
            mode: .bloom,
            targetTenths: 0,
            temperatureC: 94,
            remainingSafetyWaterMl: 50,
            bloomSeconds: 120
        )
        #expect(longBloom.preinfusionSeconds == 123)
        #expect(HotSwitchFramePolicy.permits(longBloom))
    }

    @Test("HotSwitchFrameBuilder rejects out-of-range inputs and HotSwitchFramePolicy rejects unsafe mutations")
    func hotSwitchFrameBuilderAndPolicyRejections() throws {
        // Builder range checks
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 74, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 106, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 0)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 501)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 9, temperatureC: 93, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .pressureFollow, targetTenths: 121, temperatureC: 93, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 9, temperatureC: 93, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 101, temperatureC: 93, remainingSafetyWaterMl: 80)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .bloom, targetTenths: 0, temperatureC: 93, remainingSafetyWaterMl: 80, bloomSeconds: 0)
        }
        #expect(throws: ProtocolError.self) {
            _ = try HotSwitchFrameBuilder.build(mode: .bloom, targetTenths: 0, temperatureC: 93, remainingSafetyWaterMl: 80, bloomSeconds: 121)
        }

        // Unsafe mutations of constant pressure frame
        let constant = try HotSwitchFrameBuilder.build(mode: .pressureConstant, targetTenths: 90, temperatureC: 93, remainingSafetyWaterMl: 80)
        var mutated = constant
        mutated.firstDurationSeconds = 0
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.firstDurationSeconds = 30
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.segmentCount = 1
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.target2 = 60
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.slot = 1
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.maximumWaterMl = 0
        #expect(!HotSwitchFramePolicy.permits(mutated))

        mutated = constant
        mutated.maximumWaterMl = 501
        #expect(!HotSwitchFramePolicy.permits(mutated))

        // Unsafe mutations of flow frame
        let flow = try HotSwitchFrameBuilder.build(mode: .flow, targetTenths: 20, temperatureC: 94, remainingSafetyWaterMl: 60)
        var badFlow = flow
        badFlow.firstSegmentFlowMode = false
        #expect(!HotSwitchFramePolicy.permits(badFlow))

        badFlow = flow
        badFlow.preinfusionSeconds = 5
        #expect(!HotSwitchFramePolicy.permits(badFlow))

        badFlow = flow
        badFlow.firstDurationSeconds = 0
        #expect(!HotSwitchFramePolicy.permits(badFlow))

        // Unsafe mutations of bloom frame
        let bloom = try HotSwitchFrameBuilder.build(mode: .bloom, targetTenths: 0, temperatureC: 94, remainingSafetyWaterMl: 50, bloomSeconds: 18)
        var badBloom = bloom
        badBloom.firstFlowTenths = 20
        #expect(!HotSwitchFramePolicy.permits(badBloom))

        badBloom = bloom
        badBloom.target1 = 6
        #expect(!HotSwitchFramePolicy.permits(badBloom))

        badBloom = bloom
        badBloom.target2 = 12
        #expect(!HotSwitchFramePolicy.permits(badBloom))

        badBloom = bloom
        badBloom.firstDurationSeconds = 254
        #expect(!HotSwitchFramePolicy.permits(badBloom))

        badBloom = bloom
        badBloom.pressureLogic = true
        #expect(!HotSwitchFramePolicy.permits(badBloom))
    }

    // MARK: - 2. AdvancedCurveProfile & AdvancedCurveCatalog

    @Test("AdvancedCurveProfile validates 1..20 stages, monotonic weights, guardrails, and editing helpers")
    func advancedCurveProfileValidationAndHelpers() throws {
        // 1-stage valid
        let single = AdvancedCurveProfile(stages: [
            .init(name: "Single", action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 25),
        ])
        try single.validate()
        #expect(!single.requiresScale)
        #expect(single.finalTargetWeightHundredthsGram == 0)
        #expect(single.effectiveSafetyTimeoutSeconds(at: 0) == 33) // 25 + 8
        #expect(single.effectiveSafetyWaterMl(at: 0) == 78) // round(25 * 2.5 + 15) = 78
        #expect(single.totalSafetyWaterBudgetMl == 78)

        // 20-stage valid, 21-stage invalid, 0-stage invalid
        let twenty = makeTwentyStageProfile()
        try twenty.validate()
        #expect(twenty.stages.count == 20)
        #expect(twenty.totalSafetyWaterBudgetMl == 500) // clamped at MAX_SAFETY_WATER_ML

        #expect(throws: CurveShareError.self) {
            try AdvancedCurveProfile(stages: []).validate()
        }
        var twentyOne = twenty
        twentyOne.stages.append(.init(action: .pressureConstant, targetTenths: 60, exitType: .weight, exitValue: 4500))
        #expect(throws: CurveShareError.self) {
            try twentyOne.validate()
        }

        // Non-monotonic weight exits rejected
        let nonMonotonic = AdvancedCurveProfile(stages: [
            .init(action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 2000),
            .init(action: .pressureConstant, targetTenths: 60, exitType: .weight, exitValue: 2000),
        ])
        #expect(throws: CurveShareError.self) {
            try nonMonotonic.validate()
        }

        // Bloom non-time exit or non-zero target rejected
        #expect(throws: CurveShareError.self) {
            try AdvancedCurveProfile(stages: [
                .init(action: .bloom, targetTenths: 0, exitType: .weight, exitValue: 200),
            ]).validate()
        }
        #expect(throws: CurveShareError.self) {
            try AdvancedCurveProfile(stages: [
                .init(action: .bloom, targetTenths: 10, exitType: .time, exitValue: 10),
            ]).validate()
        }

        // Compensation validation
        #expect(throws: CurveShareError.self) {
            try AdvancedCurveProfile(
                stages: [.init(action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 3000)],
                compensationHundredthsGram: 3000
            ).validate()
        }
        #expect(throws: CurveShareError.self) {
            try AdvancedCurveProfile(
                stages: [.init(action: .pressureConstant, targetTenths: 90, exitType: .weight, exitValue: 3000)],
                compensationHundredthsGram: 15
            ).validate()
        }

        // Exact silent guardrail formulas & explicit overrides
        let mixed = makeSixStageMixedBloomProfile()
        try mixed.validate()
        #expect(mixed.effectiveSafetyTimeoutSeconds(at: 0) == 22) // round((18/2.8)*1.8 + 10) = round(21.571) = 22
        #expect(mixed.effectiveSafetyWaterMl(at: 0) == 33) // 18 + 15
        #expect(mixed.effectiveSafetyTimeoutSeconds(at: 1) == 23) // 15 + 8
        #expect(mixed.effectiveSafetyWaterMl(at: 1) == 15) // bloom
        #expect(mixed.effectiveSafetyTimeoutSeconds(at: 2) == 32) // explicit override
        #expect(mixed.effectiveSafetyWaterMl(at: 2) == 75) // explicit override
        #expect(mixed.effectiveSafetyTimeoutSeconds(at: 3) == 30) // delta 14g -> round(14*1.3 + 12) = 30
        #expect(mixed.effectiveSafetyWaterMl(at: 3) == 40) // prev=1200 != 0 -> round(14*1.8 + 15) = 40
        #expect(mixed.effectiveSafetyTimeoutSeconds(at: 4) == 25) // explicit override
        #expect(mixed.effectiveSafetyWaterMl(at: 5) == 60) // explicit override

        // legacySummaryStages caps at 4 and maps bloom target to 10
        let summary = mixed.legacySummaryStages()
        #expect(summary.count == 4)
        #expect(summary[0] == .init(target: 28, waterTenthsMl: 180))
        #expect(summary[1] == .init(target: 10, waterTenthsMl: 150))
        #expect(summary[2] == .init(target: 85, waterTenthsMl: 750))
        #expect(summary[3] == .init(target: 70, waterTenthsMl: 400))

        // permitsHotSwitchParameters
        for idx in mixed.stages.indices {
            let params = try mixed.buildStageParameters(stageIndex: idx, temperatureC: 93, remainingSafetyWaterMl: 80)
            #expect(mixed.permitsHotSwitchParameters(temperatureC: 93, parameters: params))
            #expect(!mixed.permitsHotSwitchParameters(temperatureC: 94, parameters: params))
        }
        let overBudget = try HotSwitchFrameBuilder.build(
            mode: .pressureConstant,
            targetTenths: 70,
            temperatureC: 93,
            remainingSafetyWaterMl: mixed.totalSafetyWaterBudgetMl + 1
        )
        #expect(!mixed.permitsHotSwitchParameters(temperatureC: 93, parameters: overBudget))

        // removeStageAt & duplicateStageAt
        let (removedSingle, idxSingle) = single.removeStageAt(0, selectedIndex: 0)
        #expect(removedSingle == single && idxSingle == 0)

        let (duplicated, dupSelected) = mixed.duplicateStageAt(2)
        #expect(duplicated.stages.count == 7)
        #expect(dupSelected == 3)
        #expect(duplicated.stages[3].exitValue == 1700) // 1200 + 500
        try duplicated.validate()

        let (removedDup, remSelected) = duplicated.removeStageAt(2, selectedIndex: 4)
        #expect(removedDup.stages.count == 6)
        #expect(remSelected == 3)
        try removedDup.validate()

        let (atMax, atMaxSel) = twenty.duplicateStageAt(0)
        #expect(atMax.stages.count == 20 && atMaxSel == 0)

        // isPresetId regex hygiene
        #expect(AdvancedCurveProfile.isPresetId("adv-preset-classic-9to6"))
        #expect(AdvancedCurveProfile.isPresetId("adv-preset-a"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset-"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset--bad"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset-bad-"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset-bad--dash"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset-Upper"))
        #expect(!AdvancedCurveProfile.isPresetId("adv-preset-classic\n"))
        #expect(!AdvancedCurveProfile.isPresetId(Self.fixedDraftId))
    }

    @Test("AdvancedCurveCatalog exposes exact 4 bilingual presets with zero CJK leakage in English")
    func advancedCurveCatalogBilingualParity() throws {
        let templates = AdvancedCurveCatalog.templates
        #expect(templates.count == 4)
        #expect(templates.map(\.id) == [
            "adv-preset-classic-9to6",
            "adv-preset-flow-adaptive",
            "adv-preset-blooming",
            "adv-preset-turbo",
        ])

        var totalStageNames = 0
        for spec in templates {
            try spec.profile.validate()
            #expect(spec.profile.compensationHundredthsGram == 0)
            #expect(spec.profile.requiresScale)
            #expect(spec.profile.finalTargetWeightHundredthsGram > 0)
            #expect(spec.stageNamesZh.count == spec.profile.stages.count)
            #expect(spec.stageNamesEn.count == spec.profile.stages.count)
            totalStageNames += spec.profile.stages.count

            let zhProfile = AdvancedCurveCatalog.localizedProfile(for: spec, localeIsZh: true)
            let enProfile = AdvancedCurveCatalog.localizedProfile(for: spec, localeIsZh: false)
            #expect(zhProfile.stages.map(\.name) == spec.stageNamesZh)
            #expect(enProfile.stages.map(\.name) == spec.stageNamesEn)
            for enName in enProfile.stages.map(\.name) + [spec.nameEn, spec.shortNameEn] {
                #expect(!enName.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
            }

            let zhDoc = try AdvancedCurveCatalog.toDocument(spec, localeIsZh: true)
            let enDoc = try AdvancedCurveCatalog.toDocument(spec, localeIsZh: false)
            #expect(zhDoc.isBuiltInPreset && zhDoc.isAdvancedMode && zhDoc.isEditable)
            #expect(enDoc.name == spec.nameEn)
            #expect(CustomCurveAdapter.profile(zhDoc, scaleConnected: false, slot: 7) != nil)
            #expect(CustomCurveAdapter.profile(zhDoc, scaleConnected: true, slot: 7) != nil)
        }
        #expect(totalStageNames == 13)

        // Exact parameter spot-check on all 4 presets
        let classic = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idClassic9To6))
        #expect(classic.temperatureC == 93 && classic.category == "中烘" && classic.profile.stages.count == 4)
        #expect(classic.profile.stages.map(\.targetTenths) == [20, 90, 60, 15])
        #expect(classic.profile.stages.map(\.exitValue) == [150, 2500, 3200, 3600])

        let flowAdaptive = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idFlowAdaptive))
        #expect(flowAdaptive.temperatureC == 93 && flowAdaptive.category == "中烘" && flowAdaptive.profile.stages.count == 3)
        #expect(flowAdaptive.profile.stages[1].action == .pressureFollow)
        #expect(flowAdaptive.profile.stages[0].exitType == .time && flowAdaptive.profile.stages[0].exitValue == 8)

        let blooming = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming))
        #expect(blooming.temperatureC == 94 && blooming.category == "浅烘" && blooming.profile.stages.count == 4)
        #expect(blooming.profile.stages[1].action == .bloom && blooming.profile.stages[1].exitValue == 18)
        let bloomingDoc = try AdvancedCurveCatalog.toDocument(blooming, localeIsZh: true)
        #expect(bloomingDoc.controlMode == .flow)

        let turbo = try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idTurbo))
        #expect(turbo.temperatureC == 92 && turbo.category == "超萃" && turbo.profile.stages.count == 2)
        #expect(turbo.profile.finalTargetWeightHundredthsGram == 4800)

        #expect(AdvancedCurveCatalog.builtInDocuments(localeIsZh: false).count == 4)
    }

    // MARK: - 3. AdvancedCurveMapper

    @Test("AdvancedCurveMapper performs lossless upgrade, full downgrade assessment, and valid Schema 3 downgrade")
    func advancedCurveMapperUpgradeAndDowngrade() throws {
        // Traditional Schema 3 flow curve with firstDuration + preinfusion + compensation -> lossless upgrade + lossless downgrade
        let traditionalFlow = CustomCurveDocument(
            id: Self.fixedDraftId,
            name: "Flow + Bloom",
            temperatureC: 94,
            targetHundredthsGram: 3800,
            controlMode: .flow,
            stages: [
                .init(target: 25, waterTenthsMl: 0),
                .init(target: 22, waterTenthsMl: 500),
            ],
            totalWaterLimitMl: 80,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: false,
                preinfusionSeconds: 12,
                firstDurationSeconds: 8,
                compensationHundredthsGram: 155,
                inactiveStages: [.init(target: 0, waterTenthsMl: 0), .init(target: 0, waterTenthsMl: 0)]
            ),
            category: "浅烘"
        )
        let upgraded = try AdvancedCurveMapper.fromTraditional(traditionalFlow)
        #expect(upgraded.stages.count == 3)
        #expect(upgraded.stages[0].action == .pressureConstant && upgraded.stages[0].exitType == .time && upgraded.stages[0].exitValue == 8)
        #expect(upgraded.stages[1].action == .bloom && upgraded.stages[1].exitType == .time && upgraded.stages[1].exitValue == 12)
        #expect(upgraded.stages[2].action == .flow && upgraded.stages[2].exitType == .weight && upgraded.stages[2].exitValue == 3800)
        #expect(upgraded.compensationHundredthsGram == 150) // truncated toward zero to step 10

        let losslessCheck = AdvancedCurveMapper.assessDowngrade(upgraded)
        #expect(losslessCheck.lossless)
        #expect(losslessCheck.reasons.isEmpty)

        // All 6 DowngradeReasons verified
        let sixStage = makeSixStageMixedBloomProfile()
        let sixCheck = AdvancedCurveMapper.assessDowngrade(sixStage)
        #expect(!sixCheck.lossless)
        #expect(sixCheck.reasons.contains(.tooManyStages))
        #expect(sixCheck.reasons.contains(.mixedPressureFlow))
        #expect(sixCheck.reasons.contains(.weightStageCuts))
        #expect(sixCheck.reasons.contains(.safetyGuardOverrides))

        let badBloomAndMidTime = AdvancedCurveProfile(stages: [
            .init(action: .bloom, targetTenths: 0, exitType: .time, exitValue: 5),
            .init(action: .pressureConstant, targetTenths: 90, exitType: .time, exitValue: 15),
        ])
        let badCheck = AdvancedCurveMapper.assessDowngrade(badBloomAndMidTime)
        #expect(badCheck.reasons.contains(.unsupportedBloomPosition))
        #expect(badCheck.reasons.contains(.midTimeStageCuts))

        // Downgrade 20-stage & preset documents to valid Schema 3 draft documents
        let presetDoc = try AdvancedCurveCatalog.toDocument(
            try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idClassic9To6)),
            localeIsZh: true
        )
        let downgradedPreset = try AdvancedCurveMapper.toTraditionalDocument(from: presetDoc)
        #expect(!downgradedPreset.isAdvancedMode)
        #expect(downgradedPreset.id.hasPrefix("draft-"))
        #expect(!downgradedPreset.isBuiltInPreset)
        #expect(downgradedPreset.configuration != nil)
        #expect(CustomCurveAdapter.profile(downgradedPreset, scaleConnected: false, slot: 7) != nil)
        #expect(CustomCurveAdapter.profile(downgradedPreset, scaleConnected: true, slot: 7) != nil)

        let downgradedTwenty = try AdvancedCurveMapper.toTraditionalDocument(
            id: Self.fixedDraftId,
            name: "Downgraded 20",
            temperatureC: 93,
            category: "中烘",
            profile: makeTwentyStageProfile()
        )
        try downgradedTwenty.validate()
        #expect(!downgradedTwenty.isAdvancedMode)
        #expect((1...4).contains(downgradedTwenty.stages.count))
        #expect(CustomCurveAdapter.profile(downgradedTwenty, scaleConnected: false, slot: 7) != nil)
        #expect(CustomCurveAdapter.profile(downgradedTwenty, scaleConnected: true, slot: 7) != nil)

        // Bloom-only single stage falls back cleanly to a valid Schema 3 document
        let bloomOnly = AdvancedCurveProfile(stages: [
            .init(action: .bloom, targetTenths: 0, exitType: .time, exitValue: 10),
        ])
        let downgradedBloom = try AdvancedCurveMapper.toTraditionalDocument(
            id: Self.fixedDraftId,
            name: " ",
            temperatureC: 93,
            category: nil,
            profile: bloomOnly
        )
        try downgradedBloom.validate()
        #expect(downgradedBloom.name == "Curve")
        #expect(downgradedBloom.stages.count == 1)
        #expect(downgradedBloom.configuration != nil)
        #expect(downgradedBloom.controlMode == .pressure)

        // Single-stage pressure-follow curve pads to 2 stages and passes CustomCurveAdapter
        let singleFollow = AdvancedCurveProfile(stages: [
            .init(action: .pressureFollow, targetTenths: 85, exitType: .water, exitValue: 400),
        ])
        let downgradedSingleFollow = try AdvancedCurveMapper.toTraditionalDocument(
            id: Self.fixedDraftId,
            name: "Single Follow",
            temperatureC: 93,
            category: "中烘",
            profile: singleFollow
        )
        #expect(downgradedSingleFollow.stages.count == 2)
        #expect(downgradedSingleFollow.configuration?.pressureLogic == true)
        #expect(CustomCurveAdapter.profile(downgradedSingleFollow, scaleConnected: false, slot: 7) != nil)
        #expect(CustomCurveAdapter.profile(downgradedSingleFollow, scaleConnected: true, slot: 7) != nil)

        // Two-stage flow curve with Stage-0 time exit preserves firstDurationSeconds=12 and passes CustomCurveAdapter
        let flowWithTimeStage0 = AdvancedCurveProfile(stages: [
            .init(action: .flow, targetTenths: 25, exitType: .time, exitValue: 12),
            .init(action: .flow, targetTenths: 18, exitType: .weight, exitValue: 3600),
        ])
        let downgradedFlowTime = try AdvancedCurveMapper.toTraditionalDocument(
            id: Self.fixedDraftId,
            name: "Flow Time Stage 0",
            temperatureC: 93,
            category: "浅烘",
            profile: flowWithTimeStage0
        )
        #expect(downgradedFlowTime.controlMode == .flow)
        #expect(downgradedFlowTime.configuration?.firstDurationSeconds == 12)
        #expect(downgradedFlowTime.stages[0].waterTenthsMl == 0)
        #expect(CustomCurveAdapter.profile(downgradedFlowTime, scaleConnected: false, slot: 7) != nil)
        #expect(CustomCurveAdapter.profile(downgradedFlowTime, scaleConnected: true, slot: 7) != nil)
    }

    // MARK: - 4. Schema 4 JSON, Fingerprint, Adapter & Sequence Exclusion

    @Test("Schema 4 JSON roundtrips cleanly, computes exact fingerprint, adapts Stage 0, and rejects sequences")
    func schema4JsonFingerprintAdapterAndSequenceRejection() throws {
        let profile = makeSixStageMixedBloomProfile()
        let doc = try makeAdvancedDocument(
            name: "Six-Stage Mixed Bloom",
            profile: profile,
            temperatureC: 94,
            category: "浅烘"
        )

        let encoded = try doc.encode()
        let rawObj = try #require(
            try JSONSerialization.jsonObject(with: Data(encoded.utf8), options: []) as? [String: Any]
        )
        #expect((rawObj["schema"] as? Int) == 4)
        #expect(rawObj["configuration"] == nil)
        #expect(rawObj["advancedProfile"] != nil)

        let decoded = try CustomCurveDocument.decode(encoded)
        #expect(decoded == doc)
        #expect(decoded.isAdvancedMode)
        #expect(decoded.isFlowStage(index: 0))
        #expect(!decoded.isFlowStage(index: 1))
        #expect(decoded.isFlowStage(index: 5))

        // Schema 4 fingerprint exact SHA-256 verification
        let fp = try CustomCurveFingerprint.of(doc)
        var expectedCanonical = "custom-curve-parameters-v1|94|4200|PRESSURE|\(doc.stages.count)|"
        for st in doc.stages {
            expectedCanonical.append("\(st.target),\(st.waterTenthsMl);")
        }
        expectedCanonical.append("|totalWaterLimitMl=\(doc.totalWaterLimitMl!)")
        expectedCanonical.append("|advanced-v4=-150")
        expectedCanonical.append(";FLOW,28,WATER,180,-1,-1")
        expectedCanonical.append(";BLOOM,0,TIME,15,-1,-1")
        expectedCanonical.append(";PRESSURE_FOLLOW,85,WEIGHT,1200,32,75")
        expectedCanonical.append(";PRESSURE_CONSTANT,70,WEIGHT,2600,-1,-1")
        expectedCanonical.append(";FLOW,18,WEIGHT,3500,25,-1")
        expectedCanonical.append(";FLOW,12,WEIGHT,4200,-1,60")
        let expectedHash = SHA256.hash(data: Data(expectedCanonical.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        #expect(fp == expectedHash)

        // Renaming or changing category preserves fingerprint; editing compensation changes it
        let renamed = try makeAdvancedDocument(
            id: "draft-aaaaaaaa-bbbb-3ccc-8ddd-eeeeeeeeeeee",
            name: "Renamed Copy",
            profile: profile,
            temperatureC: 94,
            category: "中烘"
        )
        #expect(try CustomCurveFingerprint.of(renamed) == fp)

        var tweakedProfile = profile
        tweakedProfile.compensationHundredthsGram = -100
        let tweakedDoc = try makeAdvancedDocument(name: doc.name, profile: tweakedProfile, temperatureC: 94, category: "浅烘")
        #expect(try CustomCurveFingerprint.of(tweakedDoc) != fp)

        // CustomCurveAdapter Stage 0 support + CustomPressureCurveAdapter rejection
        #expect(CustomPressureCurveAdapter.profile(doc, scaleConnected: true, slot: 7) == nil)
        #expect(CustomCurveAdapter.profile(doc, scaleConnected: true, slot: 2) == nil)

        let noScaleProfile = try #require(CustomCurveAdapter.profile(doc, scaleConnected: false, slot: 7))
        #expect(noScaleProfile.parameters.slot == 7)
        #expect(noScaleProfile.parameters.variableFlowLogic && noScaleProfile.parameters.firstSegmentFlowMode)
        #expect(noScaleProfile.parameters.target1 == 28 && noScaleProfile.parameters.target2 == 28)
        #expect(noScaleProfile.parameters.firstDurationSeconds == 254)
        #expect(noScaleProfile.parameters.maximumWaterMl == profile.totalSafetyWaterBudgetMl)
        #expect(noScaleProfile.targetHundredthsGram == 0)
        #expect(noScaleProfile.compensationHundredthsGram == 0)
        #expect(HotSwitchFramePolicy.permits(noScaleProfile.parameters))

        let withScaleProfile = try #require(CustomCurveAdapter.profile(doc, scaleConnected: true, slot: 7))
        #expect(withScaleProfile.targetHundredthsGram == 4200)
        #expect(withScaleProfile.compensationHundredthsGram == -150)

        // Per-shot override clamped above previous weight exit (3500 + 50 = 3550)
        let overriddenLow = try #require(
            CustomCurveAdapter.profile(doc, scaleConnected: true, slot: 7, targetOverrideHundredthsGram: 3000)
        )
        #expect(overriddenLow.targetHundredthsGram == 3550)
        let overriddenHigh = try #require(
            CustomCurveAdapter.profile(doc, scaleConnected: true, slot: 7, targetOverrideHundredthsGram: 4800)
        )
        #expect(overriddenHigh.targetHundredthsGram == 4800)

        // CurveSequenceDocument rejects Schema 4 step curve and adv-preset-* sourceCurveId
        let advStepSequence = CurveSequenceDocument(
            id: "seq-11111111-2222-3333-8444-555555555555",
            name: "Invalid Adv Seq",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: .init(steps: [
                .init(sourceCurveId: doc.id, stepName: "Step 1", curve: doc, repeatCount: 2, restAfterSeconds: 10),
            ])
        )
        #expect(throws: CurveShareError.self) {
            try advStepSequence.validate()
        }
        #expect(throws: CurveShareError.self) {
            _ = try CurveShareCodec.encodeSequence(advStepSequence)
        }

        let tradStep = CustomCurveDocument(
            id: Self.fixedDraftId,
            name: "Trad Step",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .pressure,
            stages: [.init(target: 90, waterTenthsMl: 400)]
        )
        let presetRefSequence = CurveSequenceDocument(
            id: "seq-11111111-2222-3333-8444-555555555555",
            name: "Invalid Preset Ref Seq",
            targetHundredthsGram: 0,
            mode: .customGroup,
            customGroup: .init(steps: [
                .init(sourceCurveId: AdvancedCurveCatalog.idClassic9To6, stepName: "Step 1", curve: tradStep, repeatCount: 2, restAfterSeconds: 10),
            ])
        )
        #expect(throws: CurveShareError.self) {
            try presetRefSequence.validate()
        }
    }

    // MARK: - 5. Share v1/v2/v3 Codec, CRC-Before-Version & Deterministic Vectors

    @Test("CurveShareCodec supports v1/v2/v3 roundtrip, QR budget, and CRC-before-version v4 rejection")
    func shareCodecV1V2V3AndFutureVersionSecurity() throws {
        #expect(CurveShareCodec.maxSupportedVersion == 3)

        // v1 backward compatibility
        let v1Doc = CustomCurveDocument(
            id: Self.fixedDraftId,
            name: "Legacy V1",
            temperatureC: 92,
            targetHundredthsGram: 3600,
            controlMode: .pressure,
            stages: [.init(target: 30, waterTenthsMl: 150), .init(target: 90, waterTenthsMl: 450)],
            totalWaterLimitMl: 70
        )
        let v1Payload = try CurveShareCodec.encodeSingle(v1Doc, includeUuid: true)
        #expect(try CurveShareCodec.decodeSingle(v1Payload) == v1Doc)

        // v2 backward compatibility
        let v2Seq = CurveSequenceDocument(
            id: "seq-22222222-2222-3222-8222-222222222222",
            name: "Legacy V2",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: .init(pours: 4, waterPerPourMl: 50, flowTenthsMlPerSecond: 35, cycleEverySeconds: 30, startTemperatureC: 93, doseTenthsGram: 150)
        )
        let v2Payload = try CurveShareCodec.encodeSequence(v2Seq)
        let decodedV2 = try CurveShareCodec.decodeSequence(v2Payload)
        #expect(decodedV2.name == v2Seq.name && decodedV2.autoPour == v2Seq.autoPour)

        // v3: 6-stage mixed + bloom + negative compensation + safety overrides + category
        let sixDoc = try makeAdvancedDocument(
            name: "六段压流闷蒸测试",
            profile: makeSixStageMixedBloomProfile(),
            temperatureC: 94,
            category: "浅烘"
        )
        let sixPayloadNoUuid = try CurveShareCodec.encodeSingle(sixDoc, includeUuid: false)
        let sixPayloadWithUuid = try CurveShareCodec.encodeSingle(sixDoc, includeUuid: true)
        #expect(sixPayloadNoUuid.count <= 2048)
        #expect(sixPayloadWithUuid.count <= 2048)

        let decodedSixNoUuid = try CurveShareCodec.decodeSingle(sixPayloadNoUuid)
        #expect(decodedSixNoUuid.id.hasPrefix("draft-"))
        #expect(decodedSixNoUuid.id != sixDoc.id)
        #expect(decodedSixNoUuid.name == sixDoc.name)
        #expect(decodedSixNoUuid.category == "浅烘")
        #expect(decodedSixNoUuid.temperatureC == 94)
        #expect(decodedSixNoUuid.targetHundredthsGram == 4200)
        #expect(decodedSixNoUuid.advancedProfile == sixDoc.advancedProfile)
        // Deterministic UUIDv3 stability across repeated decodes
        #expect(try CurveShareCodec.decodeSingle(sixPayloadNoUuid).id == decodedSixNoUuid.id)

        let decodedSixWithUuid = try CurveShareCodec.decodeSingle(sixPayloadWithUuid)
        #expect(decodedSixWithUuid == sixDoc)

        // v3: preset curve encoded with includeUuid:true must omit UUID flag and generate deterministic draft-*
        let presetDoc = try AdvancedCurveCatalog.toDocument(
            try #require(AdvancedCurveCatalog.template(for: AdvancedCurveCatalog.idBlooming)),
            localeIsZh: true
        )
        let presetPayload = try CurveShareCodec.encodeSingle(presetDoc, includeUuid: true)
        let decodedPreset = try CurveShareCodec.decodeSingle(presetPayload)
        #expect(decodedPreset.id.hasPrefix("draft-"))
        #expect(!decodedPreset.isBuiltInPreset)
        #expect(decodedPreset.controlMode == .flow)
        #expect(decodedPreset.category == "浅烘")
        #expect(decodedPreset.advancedProfile == presetDoc.advancedProfile)

        // v3: 20-stage max curve QR size budget + URL + deep link roundtrip
        let twentyDoc = try makeAdvancedDocument(
            name: "Decent 20-Stage Max Test",
            profile: makeTwentyStageProfile(),
            temperatureC: 93,
            category: "中烘"
        )
        let twentyPayload = try CurveShareCodec.encodeSingle(twentyDoc, includeUuid: false)
        let twentyUrl = try CurveShareCodec.encodeShareUrl(twentyDoc)
        let twentyDeepLink = try CurveShareCodec.encodeDeepLink(twentyDoc)
        #expect(twentyPayload.count <= 2048)
        #expect(twentyUrl.count <= 2048)
        #expect(try CurveShareCodec.decodeSingle(twentyPayload).advancedProfile == twentyDoc.advancedProfile)
        if case .singleCurve(let fromUrl) = try CurveShareCodec.decodeAnyImportInput(twentyUrl) {
            #expect(fromUrl.advancedProfile == twentyDoc.advancedProfile)
        } else {
            Issue.record("Expected singleCurve from v3 share URL")
        }
        if case .singleCurve(let fromDeep) = try CurveShareCodec.decodeAnyImportInput(twentyDeepLink) {
            #expect(fromDeep.advancedProfile == twentyDoc.advancedProfile)
        } else {
            Issue.record("Expected singleCurve from v3 deep link")
        }

        // v3: 1-bit flip fails CRC-16/CCITT-FALSE
        var mutatedBytes = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(sixPayloadNoUuid))
        mutatedBytes[mutatedBytes.count / 2] ^= 0x01
        let flippedPayload = CurveShareCodec.encodeBase64UrlNoPadding(mutatedBytes)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveShareCodec.decodeSingle(flippedPayload)
        }

        // Valid-CRC v4 fails with unsupportedVersion(4, 3); corrupted-CRC v4 fails checksumMismatch
        let validV4 = makeFramedSharePayload(body: [0x04, 0x00, 93, 0x0E, 0x10, 0x00, 0x00, 0x01, 0x00, 0x01], corruptCRC: false)
        #expect(throws: CurveShareError.unsupportedVersion(found: 4, maxSupported: 3)) {
            _ = try CurveShareCodec.decodeSharePayload(validV4)
        }
        let corruptV4 = makeFramedSharePayload(body: [0x04, 0x00, 93, 0x0E, 0x10, 0x00, 0x00, 0x01, 0x00, 0x01], corruptCRC: true)
        #expect(throws: CurveShareError.checksumMismatch) {
            _ = try CurveShareCodec.decodeSharePayload(corruptV4)
        }

        // Valid-CRC v0 fails invalidPayload (not unsupportedVersion)
        let validV0 = makeFramedSharePayload(body: [0x00, 0x00, 0x01, 0x02], corruptCRC: false)
        do {
            _ = try CurveShareCodec.decodeSharePayload(validV0)
            Issue.record("Expected v0 payload to fail")
        } catch let error as CurveShareError {
            if case .invalidPayload = error {
                // expected
            } else {
                Issue.record("Expected invalidPayload for v0, got \(error)")
            }
        }

        // Invalid v3 reserved flag bits, invalid category index, and trailing bytes rejected
        let badFlagsBytes = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(sixPayloadNoUuid))
        var badFlagsBody = Array(badFlagsBytes.dropLast(2))
        badFlagsBody[1] |= 0x04 // reserved bit 2
        #expect(throws: CurveShareError.self) {
            _ = try CurveShareCodec.decodeSharePayload(makeFramedSharePayload(body: badFlagsBody))
        }

        var trailingBody = Array(badFlagsBytes.dropLast(2))
        trailingBody.append(0x00)
        #expect(throws: CurveShareError.self) {
            _ = try CurveShareCodec.decodeSharePayload(makeFramedSharePayload(body: trailingBody))
        }

        // Export deterministic Swift-encoded Share v3 vectors for cross-platform JS verification
        let rawSix = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(sixPayloadNoUuid))
        #expect(rawSix[0] == 0x03)
        #expect(rawSix[1] == 0x02) // hasCategory=true, hasUuid=false
        let rawTwenty = try #require(CurveShareCodec.decodeBase64UrlStrictNoPadding(twentyPayload))
        #expect(rawTwenty[0] == 0x03)
        #expect(rawTwenty[1] == 0x02)
        print("VECTOR_V3_6STAGE=\(sixPayloadNoUuid)")
        print("VECTOR_V3_20STAGE=\(twentyPayload)")
        print("VECTOR_V4_VALID_CRC=\(validV4)")
    }
}
