import Foundation
import HoyiProtocol

/// Yield target mode for a single-shot temporary brew override.
public enum OneShotYieldMode: Equatable, Hashable, Sendable {
    /// Explicit beverage target weight in grams (converted to hundredths of a gram).
    case weightGrams(Double)
    /// Brew-ratio driven target computed from `doseGrams * ratio`.
    case ratio(doseGrams: Double, ratio: Double)
    /// Disables weigh-to-stop (BBW) for this shot; machine runs to water limit or manual stop.
    case disabledManualStop

    /// Computes the target beverage weight in hundredths of a gram (`0...600_000`).
    public var targetHundredthsGram: Int {
        switch self {
        case .disabledManualStop:
            return 0
        case .weightGrams(let grams):
            guard grams.isFinite, grams > 0 else { return 0 }
            let raw = Int((grams * 100.0).rounded())
            return min(max(raw, 0), OneShotBrewOverride.maxTargetHundredthsGram)
        case .ratio(let doseGrams, let ratio):
            guard doseGrams.isFinite, ratio.isFinite, doseGrams > 0, ratio > 0 else { return 0 }
            let raw = Int((doseGrams * ratio * 100.0).rounded())
            return min(max(raw, 0), OneShotBrewOverride.maxTargetHundredthsGram)
        }
    }

    /// Dose implied by `.ratio(doseGrams:ratio:)`, if any.
    public var impliedDoseGrams: Double? {
        guard case .ratio(let doseGrams, _) = self, doseGrams.isFinite, doseGrams > 0 else {
            return nil
        }
        return doseGrams
    }

    /// True when BBW is explicitly disabled for this shot.
    public var isBBWDisabled: Bool {
        self == .disabledManualStop
    }
}

/// Output of applying a `OneShotBrewOverride` to base `StartParameters`.
/// Never mutates original `FactoryCurve` or `CustomCurveDocument` templates.
public struct OneShotBrewOverrideResult: Equatable, Sendable {
    public let parameters: StartParameters
    public let targetHundredthsGram: Int
    public let compensationHundredthsGram: Int
    public let waterLimitRelaxed: Bool
    public let originalMaximumWaterMl: Int
    public let adjustedMaximumWaterMl: Int
    public let originalLastStageWaterTenthsMl: Int
    public let adjustedLastStageWaterTenthsMl: Int
    public let estimatedAbsorptionMl: Int
    public let notices: [String]
    public let preheatCapWarning: String?

    public init(
        parameters: StartParameters,
        targetHundredthsGram: Int,
        compensationHundredthsGram: Int,
        waterLimitRelaxed: Bool,
        originalMaximumWaterMl: Int,
        adjustedMaximumWaterMl: Int,
        originalLastStageWaterTenthsMl: Int,
        adjustedLastStageWaterTenthsMl: Int,
        estimatedAbsorptionMl: Int,
        notices: [String],
        preheatCapWarning: String?
    ) {
        self.parameters = parameters
        self.targetHundredthsGram = targetHundredthsGram
        self.compensationHundredthsGram = compensationHundredthsGram
        self.waterLimitRelaxed = waterLimitRelaxed
        self.originalMaximumWaterMl = originalMaximumWaterMl
        self.adjustedMaximumWaterMl = adjustedMaximumWaterMl
        self.originalLastStageWaterTenthsMl = originalLastStageWaterTenthsMl
        self.adjustedLastStageWaterTenthsMl = adjustedLastStageWaterTenthsMl
        self.estimatedAbsorptionMl = estimatedAbsorptionMl
        self.notices = notices
        self.preheatCapWarning = preheatCapWarning
    }
}

/// Ephemeral single-shot parameter override scoped to one active curve and cleared after extraction.
/// Applies only to App-initiated extractions (never affects physical left-lever `slot 6/7` shots).
public struct OneShotBrewOverride: Equatable, Hashable, Sendable {
    public static let temperatureRange: ClosedRange<Int> = 75...105
    public static let maxTargetHundredthsGram: Int = 600_000
    public static let defaultEstimatedDoseGrams: Double = 18.0
    public static let puckAbsorptionMultiplier: Double = 2.0
    public static let minWaterHeadroomMl: Int = 15
    public static let waterTightnessMarginMl: Int = 5
    public static let maxCustomStageWaterTenthsMl: Int = 9_990
    public static let fw114StudioPreheatMaxC: Int = 96
    public static let presetRatios: [Double] = [1.5, 2.0, 2.2, 2.5, 3.0]

    public let curveId: String
    public var temperatureC: Int?
    public var yieldMode: OneShotYieldMode?
    public var estimatedDoseGrams: Double?
    public var predictiveStopEnabled: Bool?

    public init(
        curveId: String,
        temperatureC: Int? = nil,
        yieldMode: OneShotYieldMode? = nil,
        estimatedDoseGrams: Double? = nil,
        predictiveStopEnabled: Bool? = nil
    ) {
        self.curveId = curveId
        self.temperatureC = temperatureC
        self.yieldMode = yieldMode
        self.estimatedDoseGrams = estimatedDoseGrams
        self.predictiveStopEnabled = predictiveStopEnabled
    }

    public var isEmpty: Bool {
        temperatureC == nil && yieldMode == nil && predictiveStopEnabled == nil
    }

    /// Dose used for puck water absorption estimation (`~2 × dose`).
    public var effectiveDoseGrams: Double {
        if let ratioDose = yieldMode?.impliedDoseGrams {
            return min(max(ratioDose, 0.0), 100.0)
        }
        if let estimatedDoseGrams, estimatedDoseGrams.isFinite, estimatedDoseGrams > 0 {
            return min(max(estimatedDoseGrams, 0.0), 100.0)
        }
        return Self.defaultEstimatedDoseGrams
    }

    /// Resolves the target weight in hundredths of a gram given the base curve's target weight.
    public func resolvedTargetHundredthsGram(baseTargetHundredthsGram: Int) -> Int {
        guard let yieldMode else {
            return min(max(baseTargetHundredthsGram, 0), Self.maxTargetHundredthsGram)
        }
        return yieldMode.targetHundredthsGram
    }

    /// Studio `0x11` preheat upper bound for the given firmware integer (`0x114` caps at `96°C`).
    public static func studioPreheatCeilingC(firmwareInteger: Int?) -> Int {
        if firmwareInteger == CoffeeFirmwareProfiles.fw114 {
            return fw114StudioPreheatMaxC
        }
        return temperatureRange.upperBound
    }

    /// Returns a human-readable warning when Studio `0x11` preheat exceeds firmware `1.1.4`'s `96°C` cap.
    public static func preheatCapWarning(
        requestedTemperatureC: Int,
        studioMode: Bool,
        firmwareInteger: Int?
    ) -> String? {
        guard studioMode,
              firmwareInteger == CoffeeFirmwareProfiles.fw114,
              requestedTemperatureC > fw114StudioPreheatMaxC else {
            return nil
        }
        return "固件 1.1.4 的 Studio 预热（0x11）上限为 \(fw114StudioPreheatMaxC)°C；目标 \(requestedTemperatureC)°C 超出预热上限，请先调整冲泡锅炉设定温度或降至 ≤\(fw114StudioPreheatMaxC)°C。"
    }

    /// Pure function applying a one-shot override onto base `StartParameters` (factory or custom).
    ///
    /// - Overrides `temperatureC` (`75...105°C`).
    /// - Resolves target weight from `.weightGrams`, `.ratio(dose, ratio)`, or `.disabledManualStop`.
    /// - When target beverage weight could prematurely hit `maximumWaterMl` or active segment water
    ///   after subtracting estimated puck absorption (`~2 × dose`), safely relaxes `maximumWaterMl`
    ///   and the last active stage's water quota within `CustomCurveStartPolicy` /
    ///   `CustomPressureStartPolicy` bounds without mutating any saved curve template.
    public static func apply(
        to baseParameters: StartParameters,
        override: OneShotBrewOverride,
        baseTargetHundredthsGram: Int,
        baseCompensationHundredthsGram: Int = 0,
        scaleConnected: Bool = true,
        firmwareInteger: Int? = nil,
        studioMode: Bool = false
    ) -> OneShotBrewOverrideResult? {
        guard (1...4).contains(baseParameters.segmentCount) else { return nil }

        var adjusted = baseParameters
        if let requestedTemp = override.temperatureC {
            guard temperatureRange.contains(requestedTemp) else { return nil }
            adjusted.temperatureC = requestedTemp
        } else {
            guard temperatureRange.contains(adjusted.temperatureC) else { return nil }
        }

        let desiredTarget = override.resolvedTargetHundredthsGram(baseTargetHundredthsGram: baseTargetHundredthsGram)
        let effectiveTarget = scaleConnected ? desiredTarget : 0
        guard (0...maxTargetHundredthsGram).contains(effectiveTarget) else { return nil }

        // Ensure ExtractionPolicy invariant: `target == 0 || compensation < target`.
        let effectiveCompensation: Int
        if effectiveTarget == 0 {
            effectiveCompensation = 0
        } else if baseCompensationHundredthsGram >= effectiveTarget {
            effectiveCompensation = max(0, effectiveTarget - 10)
        } else {
            effectiveCompensation = min(max(baseCompensationHundredthsGram, -10_000), 10_000)
        }

        let dose = override.effectiveDoseGrams
        let absorptionMl = Int((dose * puckAbsorptionMultiplier).rounded(.up))
        let originalMaxWater = baseParameters.maximumWaterMl
        let originalLastStageTenths = stageWaterTenths(of: baseParameters, index: baseParameters.segmentCount - 1)
        var adjustedLastStageTenths = originalLastStageTenths
        var waterRelaxed = false
        var notices: [String] = []

        let activeAssignedMl = assignedWaterMl(of: adjusted)
        let shouldCheckWaterHeadroom = scaleConnected
            && effectiveTarget > 0
            && (override.yieldMode != nil || effectiveTarget > baseTargetHundredthsGram)

        if shouldCheckWaterHeadroom {
            let targetYieldMl = Int((Double(effectiveTarget) / 100.0).rounded(.up))
            let maxWaterAvailableYield = adjusted.maximumWaterMl - absorptionMl
            let assignedAvailableYield = activeAssignedMl - absorptionMl
            let needsRelax = maxWaterAvailableYield < (targetYieldMl + waterTightnessMarginMl)
                || assignedAvailableYield < (targetYieldMl + waterTightnessMarginMl)

            if needsRelax {
                let headroomMl = max(minWaterHeadroomMl, Int((Double(targetYieldMl) * 0.15).rounded(.up)))
                let desiredTotalWaterMl = targetYieldMl + absorptionMl + headroomMl

                if desiredTotalWaterMl > activeAssignedMl {
                    let deltaMl = desiredTotalWaterMl - activeAssignedMl
                    let nextLastTenths = min(
                        originalLastStageTenths + (deltaMl * 10),
                        maxCustomStageWaterTenthsMl
                    )
                    // Keep exact multiples of 10 tenths (whole mL) required by CustomCurveStartPolicy.
                    adjustedLastStageTenths = (nextLastTenths / 10) * 10
                    if adjustedLastStageTenths > originalLastStageTenths {
                        setStageWaterTenths(&adjusted, index: adjusted.segmentCount - 1, value: adjustedLastStageTenths)
                        waterRelaxed = true
                    }
                }

                let newAssignedMl = assignedWaterMl(of: adjusted)
                let policyMaxAllowed = max(newAssignedMl, 800)
                let desiredMaxWaterMl = max(adjusted.maximumWaterMl, max(desiredTotalWaterMl, newAssignedMl))
                let clampedMaxWaterMl = min(max(desiredMaxWaterMl, 1), policyMaxAllowed)
                if clampedMaxWaterMl > adjusted.maximumWaterMl {
                    adjusted.maximumWaterMl = clampedMaxWaterMl
                    waterRelaxed = true
                }

                if waterRelaxed {
                    let targetGramsText = String(
                        format: "%.1f",
                        locale: Locale(identifier: "en_US_POSIX"),
                        Double(effectiveTarget) / 100.0
                    )
                    notices.append(
                        "目标液重 \(targetGramsText) g（估粉吸水约 \(absorptionMl) mL）已自动放宽本次水量上限（\(originalMaxWater)→\(adjusted.maximumWaterMl) mL）及末段配额（\(originalLastStageTenths / 10)→\(adjustedLastStageTenths / 10) mL），防提前撞停。"
                    )
                }
            }
        }

        // Mutated start frames use temporary slot 7 so CustomCurveStartPolicy accepts them
        // without forging factory wire proofs for slots 1...5.
        if adjusted != baseParameters {
            adjusted.slot = 7
        }

        let policyPermitted = CustomCurveStartPolicy.permits(adjusted)
            || CustomPressureStartPolicy.permits(adjusted)
        if adjusted != baseParameters && !policyPermitted {
            return nil
        }
        guard (try? CoffeeCommands.start(adjusted)) != nil else { return nil }

        let preheatWarning = preheatCapWarning(
            requestedTemperatureC: adjusted.temperatureC,
            studioMode: studioMode,
            firmwareInteger: firmwareInteger
        )
        if let preheatWarning {
            notices.append(preheatWarning)
        }

        return OneShotBrewOverrideResult(
            parameters: adjusted,
            targetHundredthsGram: effectiveTarget,
            compensationHundredthsGram: effectiveCompensation,
            waterLimitRelaxed: waterRelaxed,
            originalMaximumWaterMl: originalMaxWater,
            adjustedMaximumWaterMl: adjusted.maximumWaterMl,
            originalLastStageWaterTenthsMl: originalLastStageTenths,
            adjustedLastStageWaterTenthsMl: adjustedLastStageTenths,
            estimatedAbsorptionMl: absorptionMl,
            notices: notices,
            preheatCapWarning: preheatWarning
        )
    }

    /// Convenience wrapper applying this override to `StartParameters`.
    public func apply(
        to baseParameters: StartParameters,
        baseTargetHundredthsGram: Int,
        baseCompensationHundredthsGram: Int = 0,
        scaleConnected: Bool = true,
        firmwareInteger: Int? = nil,
        studioMode: Bool = false
    ) -> OneShotBrewOverrideResult? {
        Self.apply(
            to: baseParameters,
            override: self,
            baseTargetHundredthsGram: baseTargetHundredthsGram,
            baseCompensationHundredthsGram: baseCompensationHundredthsGram,
            scaleConnected: scaleConnected,
            firmwareInteger: firmwareInteger,
            studioMode: studioMode
        )
    }

    /// Convenience wrapper applying this override onto a resolved `CurveProfile`, returning a new
    /// ephemeral `CurveProfile` alongside the structured adjustment result.
    public func apply(
        to profile: CurveProfile,
        scaleConnected: Bool? = nil,
        firmwareInteger: Int? = nil,
        studioMode: Bool = false
    ) -> (profile: CurveProfile, result: OneShotBrewOverrideResult)? {
        let effectiveScale = scaleConnected ?? profile.scaleMode ?? (profile.targetHundredthsGram > 0)
        guard let result = apply(
            to: profile.parameters,
            baseTargetHundredthsGram: profile.targetHundredthsGram,
            baseCompensationHundredthsGram: profile.compensationHundredthsGram,
            scaleConnected: effectiveScale,
            firmwareInteger: firmwareInteger,
            studioMode: studioMode
        ) else {
            return nil
        }
        let endMode: String
        if effectiveScale && result.targetHundredthsGram > 0 {
            endMode = "达到目标重量后停止"
        } else {
            endMode = "由咖啡机按水量结束"
        }
        let updatedProfile = CurveProfile(
            id: profile.id,
            name: profile.name,
            endMode: endMode,
            targetHundredthsGram: result.targetHundredthsGram,
            parameters: result.parameters,
            compensationHundredthsGram: result.compensationHundredthsGram,
            scaleMode: effectiveScale
        )
        return (updatedProfile, result)
    }

    /// Produces an updated copy of an editable `CustomCurveDocument` for explicit "write back to template"
    /// actions. Returns `nil` for non-editable documents or invalid results.
    public func applyingWriteback(
        to document: CustomCurveDocument,
        fallbackDoseGrams: Double? = nil,
        firmwareInteger: Int? = nil,
        studioMode: Bool = false
    ) -> (document: CustomCurveDocument, result: OneShotBrewOverrideResult)? {
        guard document.isEditable,
              let baseProfile = CustomCurveAdapter.profile(document, scaleConnected: true, slot: 7) else {
            return nil
        }
        var effectiveOverride = self
        if effectiveOverride.estimatedDoseGrams == nil, let fallbackDoseGrams, fallbackDoseGrams > 0 {
            effectiveOverride.estimatedDoseGrams = fallbackDoseGrams
        }
        guard let result = effectiveOverride.apply(
            to: baseProfile.parameters,
            baseTargetHundredthsGram: document.targetHundredthsGram,
            baseCompensationHundredthsGram: document.configuration?.compensationHundredthsGram ?? 0,
            scaleConnected: true,
            firmwareInteger: firmwareInteger,
            studioMode: studioMode
        ) else {
            return nil
        }

        // CustomCurveAdapter requires targetHundredthsGram % 10 == 0 and <= 200.0 g.
        let roundedTarget = ((result.targetHundredthsGram + 5) / 10) * 10
        let clampedTarget = min(
            max(roundedTarget, CustomCurveDocument.targetWeightRange.lowerBound),
            CustomCurveDocument.targetWeightRange.upperBound
        )

        var updatedStages = document.stages
        if result.waterLimitRelaxed, !updatedStages.isEmpty {
            let lastIdx = updatedStages.count - 1
            let lastStage = updatedStages[lastIdx]
            updatedStages[lastIdx] = CustomCurveDocument.Stage(
                target: lastStage.target,
                waterTenthsMl: result.adjustedLastStageWaterTenthsMl
            )
        }

        let newAssignedWaterMl = updatedStages.reduce(0) { $0 + $1.waterTenthsMl } / 10
        let updatedWaterLimitMl: Int?
        if result.waterLimitRelaxed {
            updatedWaterLimitMl = min(
                max(result.adjustedMaximumWaterMl, newAssignedWaterMl),
                max(newAssignedWaterMl, 800)
            )
        } else if let existingLimit = document.totalWaterLimitMl {
            updatedWaterLimitMl = min(existingLimit, max(newAssignedWaterMl, 800))
        } else {
            updatedWaterLimitMl = nil
        }

        let updatedConfiguration: CustomCurveDocument.Configuration?
        if let c = document.configuration {
            let safeComp: Int
            if clampedTarget > 0 && c.compensationHundredthsGram >= clampedTarget {
                safeComp = max(0, clampedTarget - 10)
            } else {
                safeComp = c.compensationHundredthsGram
            }
            updatedConfiguration = CustomCurveDocument.Configuration(
                pressureLogic: c.pressureLogic,
                variableFlowLogic: c.variableFlowLogic,
                firstSegmentFlowMode: c.firstSegmentFlowMode,
                preinfusionSeconds: c.preinfusionSeconds,
                firstDurationSeconds: c.firstDurationSeconds,
                compensationHundredthsGram: safeComp,
                inactiveStages: c.inactiveStages
            )
        } else {
            updatedConfiguration = nil
        }

        let updatedDoc = CustomCurveDocument(
            id: document.id,
            name: document.name,
            temperatureC: result.parameters.temperatureC,
            targetHundredthsGram: clampedTarget,
            controlMode: document.controlMode,
            stages: updatedStages,
            totalWaterLimitMl: updatedWaterLimitMl,
            configuration: updatedConfiguration,
            category: document.category
        )
        guard (try? updatedDoc.validate()) != nil,
              CustomCurveAdapter.profile(updatedDoc, scaleConnected: true, slot: 7) != nil else {
            return nil
        }
        return (updatedDoc, result)
    }

    // MARK: - Private stage water helpers

    private static func stageWaterTenths(of p: StartParameters, index: Int) -> Int {
        switch index {
        case 0: return p.firstFlowTenths
        case 1: return p.secondFlowTenths
        case 2: return p.thirdFlowTenths
        case 3: return p.fourthFlowTenths
        default: return 0
        }
    }

    private static func setStageWaterTenths(_ p: inout StartParameters, index: Int, value: Int) {
        switch index {
        case 0: p.firstFlowTenths = value
        case 1: p.secondFlowTenths = value
        case 2: p.thirdFlowTenths = value
        case 3: p.fourthFlowTenths = value
        default: break
        }
    }

    private static func assignedWaterMl(of p: StartParameters) -> Int {
        let waters = [p.firstFlowTenths, p.secondFlowTenths, p.thirdFlowTenths, p.fourthFlowTenths]
        let count = min(max(p.segmentCount, 0), 4)
        return waters.prefix(count).reduce(0, +) / 10
    }
}
