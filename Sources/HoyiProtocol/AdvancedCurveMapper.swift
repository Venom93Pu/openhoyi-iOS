import Foundation

/// Lossless / guarded conversion between Traditional (stock 1–4 stage) and Advanced (1–20 stage)
/// curve models.
public enum AdvancedCurveMapper {
    public enum DowngradeReason: String, CaseIterable, Equatable, Hashable, Sendable {
        case tooManyStages = "too_many_stages"
        case mixedPressureFlow = "mixed_pressure_flow"
        case weightStageCuts = "weight_stage_cuts"
        case midTimeStageCuts = "mid_time_stage_cuts"
        case unsupportedBloomPosition = "unsupported_bloom_position"
        case safetyGuardOverrides = "safety_guard_overrides"
    }

    public struct DowngradeCheck: Equatable, Hashable, Sendable {
        public let lossless: Bool
        public let reasons: [DowngradeReason]

        public init(lossless: Bool, reasons: [DowngradeReason]) {
            self.lossless = lossless
            self.reasons = reasons
        }
    }

    /// Losslessly upgrades a Traditional `CustomCurveDocument` into an `AdvancedCurveProfile`.
    public static func fromTraditional(_ document: CustomCurveDocument) throws -> AdvancedCurveProfile {
        if let existing = document.advancedProfile {
            try existing.validate()
            return existing
        }
        let config = document.configuration
        var stages: [AdvancedCurveProfile.Stage] = []
        let isFlowCurve = document.controlMode == .flow
        let pressureFollow = !isFlowCurve && config?.pressureLogic == true
        let firstDuration = config?.firstDurationSeconds ?? 0
        let preinfusion = config?.preinfusionSeconds ?? 0

        for (idx, st) in document.stages.enumerated() {
            let isFlowStage = document.isFlowStage(index: idx)
            let action: AdvancedCurveProfile.StageAction
            if isFlowStage {
                action = .flow
            } else if pressureFollow {
                action = .pressureFollow
            } else {
                action = .pressureConstant
            }
            let target = isFlowStage
                ? min(max(st.target, 10), 100)
                : min(max(st.target, 10), 120)

            let isLast = idx == document.stages.count - 1
            let exitType: AdvancedCurveProfile.ExitConditionType
            let exitValue: Int
            if idx == 0 && st.waterTenthsMl == 0 && firstDuration > 0 {
                exitType = .time
                exitValue = min(max(firstDuration, 1), 120)
            } else if isLast && document.targetHundredthsGram >= AdvancedCurveProfile.minWeightExitHundredthsGram {
                let rounded = ((document.targetHundredthsGram + 5) / 10) * 10
                exitType = .weight
                exitValue = min(
                    max(rounded, AdvancedCurveProfile.minWeightExitHundredthsGram),
                    AdvancedCurveProfile.maxWeightExitHundredthsGram
                )
            } else {
                let waterTenths = ((st.waterTenthsMl + 5) / 10) * 10
                exitType = .water
                exitValue = min(
                    max(waterTenths, AdvancedCurveProfile.minWaterExitTenths),
                    AdvancedCurveProfile.maxWaterExitTenths
                )
            }

            stages.append(AdvancedCurveProfile.Stage(
                name: "",
                action: action,
                targetTenths: target,
                exitType: exitType,
                exitValue: exitValue
            ))

            if idx == 0 && preinfusion > 0 && document.stages.count >= 2 {
                stages.append(AdvancedCurveProfile.Stage(
                    name: "",
                    action: .bloom,
                    targetTenths: 0,
                    exitType: .time,
                    exitValue: min(max(preinfusion, 1), 120)
                ))
            }
        }

        let comp = ((config?.compensationHundredthsGram ?? 0) / 10) * 10
        let finalWeight: Int
        if let last = stages.last, last.exitType == .weight {
            finalWeight = last.exitValue
        } else {
            finalWeight = 0
        }
        let safeComp = finalWeight > 0 ? min(comp, finalWeight - 10) : comp
        let profile = AdvancedCurveProfile(stages: stages, compensationHundredthsGram: safeComp)
        try profile.validate()
        return profile
    }

    /// Checks whether `profile` can be mapped back to Traditional (stock 1–4 stage) without losing behavior.
    public static func assessDowngrade(_ profile: AdvancedCurveProfile) -> DowngradeCheck {
        var reasons: [DowngradeReason] = []
        let bloomIndices = profile.stages.indices.filter { profile.stages[$0].action.isBloom }
        if bloomIndices.count > 1
            || (bloomIndices.count == 1 && (bloomIndices[0] != 1 || profile.stages.count < 3)) {
            reasons.append(.unsupportedBloomPosition)
        }

        let nonBloom = profile.stages.filter { !$0.action.isBloom }
        if nonBloom.count > 4 {
            reasons.append(.tooManyStages)
        }

        let hasConst = nonBloom.contains { $0.action == .pressureConstant }
        let hasFollow = nonBloom.contains { $0.action == .pressureFollow }
        let hasFlow = nonBloom.contains { $0.action == .flow }
        let validFlowCombo = hasFlow
            && !hasFollow
            && nonBloom.dropFirst().allSatisfy { $0.action == .flow }
            && (2...4).contains(nonBloom.count)
        let validPressureCombo = !hasFlow && !(hasConst && hasFollow)
        if !validFlowCombo && !validPressureCombo {
            reasons.append(.mixedPressureFlow)
        }

        let nonFinalStages = profile.stages.dropLast()
        if nonFinalStages.contains(where: { $0.exitType == .weight }) {
            reasons.append(.weightStageCuts)
        }

        for (idx, st) in profile.stages.enumerated() {
            if st.exitType == .time && !st.action.isBloom && idx > 0 {
                if !reasons.contains(.midTimeStageCuts) {
                    reasons.append(.midTimeStageCuts)
                }
            }
        }

        if profile.stages.contains(where: { $0.safetyTimeoutSeconds != nil || $0.safetyWaterMl != nil }) {
            reasons.append(.safetyGuardOverrides)
        }

        return DowngradeCheck(lossless: reasons.isEmpty, reasons: reasons)
    }

    /// Converts an `AdvancedCurveProfile` back to a valid Traditional Schema 3 `CustomCurveDocument`.
    public static func toTraditionalDocument(
        id: String,
        name: String,
        temperatureC: Int,
        category: String?,
        profile: AdvancedCurveProfile
    ) throws -> CustomCurveDocument {
        let bloomSec: Int
        if profile.stages.count > 1, profile.stages[1].action.isBloom {
            bloomSec = min(max(profile.stages[1].exitValue, 0), 127)
        } else {
            bloomSec = 0
        }

        let indexedNonBloom = Array(
            profile.stages.enumerated()
                .filter { !$0.element.action.isBloom }
                .prefix(4)
        )
        let effectiveStages: [(originalIndex: Int?, stage: AdvancedCurveProfile.Stage)] =
            indexedNonBloom.isEmpty
                ? [(
                    nil,
                    AdvancedCurveProfile.Stage(
                        action: .pressureConstant,
                        targetTenths: 90,
                        exitType: .water,
                        exitValue: 400
                    )
                )]
                : indexedNonBloom.map { ($0.offset, $0.element) }

        let flowStages = effectiveStages.filter { $0.stage.action.isFlow }.count
        let useFlow = flowStages > 0
            && effectiveStages.count >= 2
            && (flowStages == effectiveStages.count
                || (flowStages == effectiveStages.count - 1 && effectiveStages[0].stage.action.isPressure))
        let firstFlow = useFlow && effectiveStages[0].stage.action.isFlow
        let pressureLogic = !useFlow && effectiveStages.contains { $0.stage.action == .pressureFollow }
        let firstDuration: Int
        if let first = effectiveStages.first?.stage, first.exitType == .time {
            firstDuration = min(max(first.exitValue, 0), 254)
        } else {
            firstDuration = 0
        }

        var mapped: [CustomCurveDocument.Stage] = effectiveStages.enumerated().map { idx, entry in
            let st = entry.stage
            let target: Int
            if useFlow && (idx > 0 || firstFlow) {
                target = min(max(st.targetTenths, 10), 100)
            } else if useFlow {
                target = min(max(st.targetTenths, 5), 100)
            } else {
                target = min(max(st.targetTenths, idx == 0 ? 5 : 10), 120)
            }

            let rawWater: Int
            switch st.exitType {
            case .water:
                rawWater = ((st.exitValue + 5) / 10) * 10
            case .time:
                rawWater = idx == 0 ? 0 : 200
            case .weight:
                let origIdx = entry.originalIndex ?? 0
                rawWater = min(max(profile.effectiveSafetyWaterMl(at: origIdx) * 10, 100), 9990)
            }

            let flooredWater: Int
            if idx > 0 {
                flooredWater = max(rawWater, 100)
            } else if firstDuration > 0 {
                flooredWater = rawWater
            } else {
                flooredWater = max(rawWater, 100)
            }
            return CustomCurveDocument.Stage(target: target, waterTenthsMl: min(flooredWater, 9990))
        }

        if mapped.count == 1 && (useFlow || pressureLogic || bloomSec > 0 || firstDuration > 0) {
            mapped.append(CustomCurveDocument.Stage(target: useFlow ? 20 : 60, waterTenthsMl: 200))
        }

        let targetWeight = min(max(profile.finalTargetWeightHundredthsGram, 0), 20000)
        let safeComp = targetWeight > 0
            ? min(max(profile.compensationHundredthsGram, -10000), targetWeight - 10)
            : 0
        let config = CustomCurveDocument.Configuration(
            pressureLogic: pressureLogic,
            variableFlowLogic: useFlow,
            firstSegmentFlowMode: firstFlow,
            preinfusionSeconds: mapped.count >= 2 ? bloomSec : 0,
            firstDurationSeconds: firstDuration,
            compensationHundredthsGram: safeComp,
            inactiveStages: Array(repeating: CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0), count: 4 - mapped.count)
        )
        let resolvedId = AdvancedCurveProfile.isPresetId(id)
            ? "draft-\(UUID().uuidString.lowercased())"
            : id
        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Curve" : name
        let resolvedTemp = min(
            max(temperatureC, CustomCurveDocument.temperatureRange.lowerBound),
            CustomCurveDocument.temperatureRange.upperBound
        )
        let doc = CustomCurveDocument(
            id: resolvedId,
            name: resolvedName,
            temperatureC: resolvedTemp,
            targetHundredthsGram: targetWeight,
            controlMode: useFlow ? .flow : .pressure,
            stages: mapped,
            totalWaterLimitMl: mapped.reduce(0) { $0 + $1.waterTenthsMl } / 10,
            configuration: config,
            category: category,
            advancedProfile: nil
        )
        try doc.validate()
        return doc
    }

    /// Convenience overload converting an advanced `CustomCurveDocument` into a valid Traditional Schema 3 document.
    public static func toTraditionalDocument(from document: CustomCurveDocument) throws -> CustomCurveDocument {
        guard let profile = document.advancedProfile else {
            try document.validate()
            return document
        }
        return try toTraditionalDocument(
            id: document.id,
            name: document.name,
            temperatureC: document.temperatureC,
            category: document.category,
            profile: profile
        )
    }
}
