import CryptoKit
import Foundation
import HoyiData
import HoyiProtocol

/// Display-only stage entry carried on `AiCurveRecommendationCard` for unified sparkline rendering
/// and full 1–20 stage Schema 4 presentation.
public struct AiCurveCardStage: Codable, Equatable, Hashable, Sendable {
    public let controlMode: String
    public let target: Double?
    public let waterMl: Double
    public let name: String?
    public let action: String?
    public let exitType: String?
    public let exitValue: Double?
    public let effectiveSafetyTimeoutSeconds: Int?
    public let effectiveSafetyWaterMl: Int?
    public let safetyTimeoutSeconds: Int?
    public let safetyWaterMl: Int?

    public init(
        controlMode: String,
        target: Double?,
        waterMl: Double,
        name: String? = nil,
        action: String? = nil,
        exitType: String? = nil,
        exitValue: Double? = nil,
        effectiveSafetyTimeoutSeconds: Int? = nil,
        effectiveSafetyWaterMl: Int? = nil,
        safetyTimeoutSeconds: Int? = nil,
        safetyWaterMl: Int? = nil
    ) {
        self.controlMode = controlMode
        self.target = target
        self.waterMl = waterMl
        self.name = name
        self.action = action
        self.exitType = exitType
        self.exitValue = exitValue
        self.effectiveSafetyTimeoutSeconds = effectiveSafetyTimeoutSeconds
        self.effectiveSafetyWaterMl = effectiveSafetyWaterMl
        self.safetyTimeoutSeconds = safetyTimeoutSeconds
        self.safetyWaterMl = safetyWaterMl
    }
}

/// Canonical source discriminator for structured curve cards (`"local"`, `"factory-v3"`, `"advanced-preset"`).
public enum AiCurveCardSource: String, Codable, Equatable, Hashable, Sendable {
    case local = "local"
    case factoryV3 = "factory-v3"
    case advancedPreset = "advanced-preset"
}

/// Kind of structured curve card (display-only recommendation or editor-staged proposal).
public enum AiCurveCardKind: String, Codable, Equatable, Hashable, Sendable {
    case recommendation = "RECOMMENDATION"
    case create = "CREATE"
    case replace = "REPLACE"
    case copyFactory = "COPY_FACTORY"
    case transcribeScreenshot = "TRANSCRIBE_SCREENSHOT"
}

/// Provenance anchor for `COPY_FACTORY` cards copied from either a `factory-v3-*` curve
/// or a built-in `adv-preset-*` advanced curve template.
public struct AiCurveCardFactorySource: Codable, Equatable, Hashable, Sendable {
    public let source: AiCurveCardSource
    public let id: String
    public let fingerprint: String

    public init(source: AiCurveCardSource, id: String, fingerprint: String) throws {
        switch source {
        case .factoryV3:
            guard DomainProposalTextPolicy.isValidFactoryCurveId(id) else {
                throw DomainProposalValidationError.invalidArguments("Invalid factory-v3 source id: \(id)")
            }
        case .advancedPreset:
            guard DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id) else {
                throw DomainProposalValidationError.invalidArguments("Invalid advanced-preset source id: \(id)")
            }
        case .local:
            throw DomainProposalValidationError.invalidArguments("factorySource must use factory-v3 or advanced-preset")
        }
        guard !fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw DomainProposalValidationError.invalidArguments("factorySource requires fingerprint")
        }
        self.source = source
        self.id = id
        self.fingerprint = fingerprint
    }
}

/// Structured curve card invariant model supporting `"local"`, `"factory-v3"`, and `"advanced-preset"`,
/// enforcing read-only recommendation boundaries on built-in presets and carrying full 1–20 stage
/// summary & diff helpers.
public struct AiCurveCard: Equatable, Sendable {
    public let kind: AiCurveCardKind
    public let source: AiCurveCardSource
    public let curveId: String
    public let name: String
    public let document: CustomCurveDocument?
    public let before: CustomCurveDocument?
    public let factorySource: AiCurveCardFactorySource?

    public var isAdvanced: Bool {
        source == .advancedPreset || document?.isAdvancedMode == true
    }

    public init(
        kind: AiCurveCardKind,
        source: AiCurveCardSource,
        curveId: String,
        name: String,
        document: CustomCurveDocument? = nil,
        before: CustomCurveDocument? = nil,
        factorySource: AiCurveCardFactorySource? = nil
    ) throws {
        switch source {
        case .advancedPreset:
            guard kind == .recommendation,
                  before == nil,
                  factorySource == nil,
                  DomainProposalTextPolicy.isValidAdvancedPresetCurveId(curveId),
                  let document,
                  document.id == curveId,
                  document.isBuiltInPreset,
                  document.isAdvancedMode else {
                throw DomainProposalValidationError.invalidArguments(
                    "advanced-preset card only permits RECOMMENDATION with a valid built-in advanced preset document and no before/factorySource"
                )
            }
        case .factoryV3:
            guard kind == .recommendation,
                  before == nil,
                  factorySource == nil,
                  DomainProposalTextPolicy.isValidFactoryCurveId(curveId) else {
                throw DomainProposalValidationError.invalidArguments(
                    "factory-v3 card only permits RECOMMENDATION with valid factory-v3-* ID and no before/factorySource"
                )
            }
        case .local:
            guard DomainProposalTextPolicy.isValidDraftCurveId(curveId),
                  let document,
                  document.id == curveId,
                  !document.isBuiltInPreset else {
                throw DomainProposalValidationError.invalidArguments(
                    "local card requires a valid draft-* document"
                )
            }
            if kind == .copyFactory {
                guard let factorySource,
                      factorySource.source == .factoryV3 || factorySource.source == .advancedPreset else {
                    throw DomainProposalValidationError.invalidArguments(
                        "COPY_FACTORY card requires factorySource with source factory-v3 or advanced-preset"
                    )
                }
            } else {
                guard factorySource == nil else {
                    throw DomainProposalValidationError.invalidArguments(
                        "factorySource is only valid for COPY_FACTORY cards"
                    )
                }
            }
            if kind == .replace {
                guard before != nil else {
                    throw DomainProposalValidationError.invalidArguments("REPLACE card requires before baseline")
                }
            }
        }
        self.kind = kind
        self.source = source
        self.curveId = curveId
        self.name = name
        self.document = document
        self.before = before
        self.factorySource = factorySource
    }

    public static func recommendation(advancedPreset document: CustomCurveDocument) throws -> AiCurveCard {
        try AiCurveCard(
            kind: .recommendation,
            source: .advancedPreset,
            curveId: document.id,
            name: document.name,
            document: document
        )
    }

    public static func recommendation(local document: CustomCurveDocument) throws -> AiCurveCard {
        try AiCurveCard(
            kind: .recommendation,
            source: .local,
            curveId: document.id,
            name: document.name,
            document: document
        )
    }

    public static func recommendation(factory curve: FactoryCurve) throws -> AiCurveCard {
        try AiCurveCard(
            kind: .recommendation,
            source: .factoryV3,
            curveId: curve.id,
            name: curve.name
        )
    }

    public static func fromProposal(_ proposal: DomainCustomCurveProposal) throws -> AiCurveCard {
        let kind: AiCurveCardKind
        let factorySource: AiCurveCardFactorySource?
        switch proposal.operation {
        case .create:
            kind = .create
            factorySource = nil
        case .replace:
            kind = .replace
            factorySource = nil
        case .transcribeScreenshot:
            kind = .transcribeScreenshot
            factorySource = nil
        case .copyFromFactory:
            kind = .copyFactory
            guard let sourceId = proposal.factorySourceId,
                  let fp = proposal.factorySourceFingerprint,
                  let tag = proposal.factorySourceTag,
                  let srcEnum = AiCurveCardSource(rawValue: tag) else {
                throw DomainProposalValidationError.invalidArguments("Missing copy_from_factory source metadata")
            }
            factorySource = try AiCurveCardFactorySource(source: srcEnum, id: sourceId, fingerprint: fp)
        }
        return try AiCurveCard(
            kind: kind,
            source: .local,
            curveId: proposal.after.id,
            name: proposal.after.name,
            document: proposal.after,
            before: proposal.before,
            factorySource: factorySource
        )
    }

    public func badgeLabel(localeIsZh: Bool) -> String {
        switch source {
        case .advancedPreset:
            return localeIsZh ? "高级 · 预设" : "Advanced · preset"
        case .factoryV3:
            return localeIsZh ? "工厂曲线" : "Factory"
        case .local:
            if document?.isAdvancedMode == true {
                return localeIsZh ? "高级 · 自定义" : "Advanced · custom"
            }
            return localeIsZh ? "自建曲线" : "Custom"
        }
    }

    public func headerSubtitle(localeIsZh: Bool) -> String? {
        guard let document else { return nil }
        return AiCurveWritePresentation.headerSubtitle(for: document, localeIsZh: localeIsZh)
    }

    public func recipeSummaryLines(localeIsZh: Bool) -> [String] {
        guard let document else { return [] }
        return AiCurveWritePresentation.recipeLines(for: document, localeIsZh: localeIsZh)
    }

    public func changeDiffs(localeIsZh: Bool) -> [AiCurveRecipeChange] {
        guard let before, let after = document else { return [] }
        return AiCurveRecipeChanges.from(before: before, after: after, localeIsZh: localeIsZh)
    }
}

/// Full 1–20 stage recipe presentation formatter shared across HOYI.AI proposal cards and summaries.
public enum AiCurveWritePresentation {
    public static func headerSubtitle(for document: CustomCurveDocument, localeIsZh: Bool = true) -> String {
        if let adv = document.advancedProfile {
            let endText = adv.finalTargetWeightHundredthsGram > 0
                ? "\(formatHundredths(adv.finalTargetWeightHundredthsGram)) g"
                : "\(adv.totalSafetyWaterBudgetMl) mL"
            return localeIsZh
                ? "\(document.temperatureC) °C · \(adv.stages.count) 段 · \(endText)"
                : "\(document.temperatureC) °C · \(adv.stages.count) stages · \(endText)"
        }
        let waterMl = document.totalWaterLimitMl ?? (document.assignedWaterTenthsMl / 10)
        let endText = document.targetHundredthsGram > 0
            ? "\(formatHundredths(document.targetHundredthsGram)) g"
            : "\(waterMl) mL"
        return localeIsZh
            ? "\(document.temperatureC) °C · \(document.stages.count) 段 · \(endText)"
            : "\(document.temperatureC) °C · \(document.stages.count) stages · \(endText)"
    }

    /// Formats every stage (1..20 for Schema 4, 1..4 for Schema 1–3) without truncation.
    /// Bloom stages render strictly as pump-off bloom (`闷蒸（停泵）` / `Bloom (pump off)`) with zero bar or ml/s values.
    public static func recipeLines(for document: CustomCurveDocument, localeIsZh: Bool = true) -> [String] {
        if let adv = document.advancedProfile {
            return adv.stages.enumerated().map { index, stage in
                let stageDesc = advancedStageBody(stage, localeIsZh: localeIsZh)
                let title = stage.name.isEmpty
                    ? (localeIsZh ? "阶段 \(index + 1)" : "Stage \(index + 1)")
                    : "\(index + 1). \(stage.name)"
                return localeIsZh ? "\(title)：\(stageDesc)" : "\(title): \(stageDesc)"
            }
        }
        return document.stages.enumerated().map { index, stage in
            let body = legacyStageBody(document: document, index: index, stage: stage, localeIsZh: localeIsZh)
            return localeIsZh ? "阶段 \(index + 1)：\(body)" : "Stage \(index + 1): \(body)"
        }
    }

    public static func advancedStageBody(_ stage: AdvancedCurveProfile.Stage, localeIsZh: Bool = true) -> String {
        let actionText: String
        switch stage.action {
        case .pressureConstant:
            actionText = localeIsZh
                ? "恒压 \(formatTenths(stage.targetTenths)) bar"
                : "Constant \(formatTenths(stage.targetTenths)) bar"
        case .pressureFollow:
            actionText = localeIsZh
                ? "跟随压 \(formatTenths(stage.targetTenths)) bar"
                : "Follow \(formatTenths(stage.targetTenths)) bar"
        case .flow:
            actionText = localeIsZh
                ? "控流 \(formatTenths(stage.targetTenths)) ml/s"
                : "Flow \(formatTenths(stage.targetTenths)) ml/s"
        case .bloom:
            actionText = localeIsZh ? "闷蒸（停泵）" : "Bloom (pump off)"
        }

        let exitText: String
        switch stage.exitType {
        case .weight:
            exitText = localeIsZh
                ? "达 \(formatHundredths(stage.exitValue)) g"
                : "to \(formatHundredths(stage.exitValue)) g"
        case .time:
            exitText = localeIsZh
                ? "达 \(stage.exitValue) s"
                : "for \(stage.exitValue) s"
        case .water:
            exitText = localeIsZh
                ? "达 \(formatTenths(stage.exitValue)) ml"
                : "to \(formatTenths(stage.exitValue)) ml"
        }

        var guards: [String] = []
        if let timeout = stage.safetyTimeoutSeconds {
            guards.append(localeIsZh ? "超时 \(timeout)s" : "timeout \(timeout)s")
        }
        if let water = stage.safetyWaterMl {
            guards.append(localeIsZh ? "限水 \(water)ml" : "max \(water)ml")
        }
        let guardSuffix = guards.isEmpty ? "" : " [\(guards.joined(separator: ", "))]"
        return "\(actionText) · \(exitText)\(guardSuffix)"
    }

    static func legacyStageBody(
        document: CustomCurveDocument,
        index: Int,
        stage: CustomCurveDocument.Stage,
        localeIsZh: Bool
    ) -> String {
        let waterText = "\(formatTenths(stage.waterTenthsMl)) ml"
        if document.controlMode == .flowRaw {
            return localeIsZh ? "原始值 \(stage.target) · \(waterText)" : "Raw \(stage.target) · \(waterText)"
        }
        if document.isFlowStage(index: index) {
            return localeIsZh
                ? "控流 \(formatTenths(stage.target)) ml/s · \(waterText)"
                : "Flow \(formatTenths(stage.target)) ml/s · \(waterText)"
        }
        return localeIsZh
            ? "压力 \(formatTenths(stage.target)) bar · \(waterText)"
            : "Pressure \(formatTenths(stage.target)) bar · \(waterText)"
    }

    static func formatTenths(_ tenths: Int) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(tenths) / 10.0)
    }

    static func formatHundredths(_ hundredths: Int) -> String {
        let value = Double(hundredths) / 100.0
        if hundredths % 10 == 0 {
            return String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        return String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

/// Single field or stage difference between two curve documents.
public struct AiCurveRecipeChange: Equatable, Hashable, Sendable {
    public let label: String
    public let before: String
    public let after: String

    public init(label: String, before: String, after: String) {
        self.label = label
        self.before = before
        self.after = after
    }
}

/// Full 1–20 stage diff engine comparing curve mode, stage count, target weight, weight compensation,
/// temperature, water limit, and changed stages `Stage 1..maxStages` (omitting unchanged stages).
public enum AiCurveRecipeChanges {
    public static func from(
        before: CustomCurveDocument,
        after: CustomCurveDocument,
        localeIsZh: Bool = true
    ) -> [AiCurveRecipeChange] {
        var changes: [AiCurveRecipeChange] = []
        let noneText = localeIsZh ? "无" : "None"

        if before.name != after.name {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "名称" : "Name",
                before: before.name,
                after: after.name
            ))
        }
        if before.category != after.category {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "分类" : "Category",
                before: before.category ?? noneText,
                after: after.category ?? noneText
            ))
        }

        let beforeMode = modeLabel(for: before, localeIsZh: localeIsZh)
        let afterMode = modeLabel(for: after, localeIsZh: localeIsZh)
        if beforeMode != afterMode {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "曲线模式" : "Curve Mode",
                before: beforeMode,
                after: afterMode
            ))
        }

        if before.temperatureC != after.temperatureC {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "水温" : "Temperature",
                before: "\(before.temperatureC) °C",
                after: "\(after.temperatureC) °C"
            ))
        }

        let beforeTarget = effectiveTargetWeight(for: before)
        let afterTarget = effectiveTargetWeight(for: after)
        if beforeTarget != afterTarget {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "目标重量" : "Target Weight",
                before: beforeTarget > 0 ? "\(AiCurveWritePresentation.formatHundredths(beforeTarget)) g" : noneText,
                after: afterTarget > 0 ? "\(AiCurveWritePresentation.formatHundredths(afterTarget)) g" : noneText
            ))
        }

        let beforeComp = effectiveCompensation(for: before)
        let afterComp = effectiveCompensation(for: after)
        if beforeComp != afterComp {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "重量补偿" : "Weight Compensation",
                before: "\(AiCurveWritePresentation.formatHundredths(beforeComp)) g",
                after: "\(AiCurveWritePresentation.formatHundredths(afterComp)) g"
            ))
        }

        let beforeStageCount = before.advancedProfile?.stages.count ?? before.stages.count
        let afterStageCount = after.advancedProfile?.stages.count ?? after.stages.count
        if beforeStageCount != afterStageCount {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "阶段数" : "Stage Count",
                before: "\(beforeStageCount)",
                after: "\(afterStageCount)"
            ))
        }

        let beforeWater = before.advancedProfile?.totalSafetyWaterBudgetMl
            ?? before.totalWaterLimitMl
            ?? (before.assignedWaterTenthsMl / 10)
        let afterWater = after.advancedProfile?.totalSafetyWaterBudgetMl
            ?? after.totalWaterLimitMl
            ?? (after.assignedWaterTenthsMl / 10)
        if beforeWater != afterWater {
            changes.append(AiCurveRecipeChange(
                label: localeIsZh ? "水量上限" : "Water Limit",
                before: "\(beforeWater) ml",
                after: "\(afterWater) ml"
            ))
        }

        let maxStages = max(beforeStageCount, afterStageCount)
        for idx in 0..<maxStages {
            let beforeStageText = formattedStage(document: before, index: idx, localeIsZh: localeIsZh)
            let afterStageText = formattedStage(document: after, index: idx, localeIsZh: localeIsZh)
            if beforeStageText != afterStageText {
                changes.append(AiCurveRecipeChange(
                    label: localeIsZh ? "阶段 \(idx + 1)" : "Stage \(idx + 1)",
                    before: beforeStageText ?? noneText,
                    after: afterStageText ?? noneText
                ))
            }
        }

        return changes
    }

    private static func modeLabel(for doc: CustomCurveDocument, localeIsZh: Bool) -> String {
        if let adv = doc.advancedProfile {
            if adv.isMixedMode {
                return localeIsZh ? "高级模式（压/流混搭）" : "Advanced (Pressure + Flow)"
            }
            if adv.hasFlow {
                return localeIsZh ? "高级模式（控流）" : "Advanced (Flow)"
            }
            if adv.hasPressure {
                return localeIsZh ? "高级模式（压力）" : "Advanced (Pressure)"
            }
            return localeIsZh ? "高级模式（闷蒸）" : "Advanced (Bloom)"
        }
        switch doc.controlMode {
        case .pressure:
            return localeIsZh ? "传统模式（压力）" : "Traditional (Pressure)"
        case .flow:
            return localeIsZh ? "传统模式（变流）" : "Traditional (Flow)"
        case .flowRaw:
            return localeIsZh ? "原始流模式" : "Raw Flow"
        }
    }

    private static func effectiveTargetWeight(for doc: CustomCurveDocument) -> Int {
        doc.advancedProfile?.finalTargetWeightHundredthsGram ?? doc.targetHundredthsGram
    }

    private static func effectiveCompensation(for doc: CustomCurveDocument) -> Int {
        doc.advancedProfile?.compensationHundredthsGram ?? doc.configuration?.compensationHundredthsGram ?? 0
    }

    private static func formattedStage(
        document: CustomCurveDocument,
        index: Int,
        localeIsZh: Bool
    ) -> String? {
        if let adv = document.advancedProfile {
            guard adv.stages.indices.contains(index) else { return nil }
            let stage = adv.stages[index]
            let body = AiCurveWritePresentation.advancedStageBody(stage, localeIsZh: localeIsZh)
            return stage.name.isEmpty ? body : "\(stage.name) · \(body)"
        }
        guard document.stages.indices.contains(index) else { return nil }
        return AiCurveWritePresentation.legacyStageBody(
            document: document,
            index: index,
            stage: document.stages[index],
            localeIsZh: localeIsZh
        )
    }
}

/// Verified display-only curve recommendation card produced by `present_curve_cards`.
///
/// Strictly `writes: false` — tapping the card navigates to the extraction view without
/// starting extraction or writing to any device/store.
public struct AiCurveRecommendationCard: Codable, Equatable, Hashable, Identifiable, Sendable, CustomStringConvertible {
    public let id: String
    public let name: String
    public let origin: String
    public let temperatureC: Int
    public let targetWeightGrams: Double?
    public let stageCount: Int
    public let totalWaterLimitMl: Double?
    public let stages: [AiCurveCardStage]
    public let reason: String?
    public let fingerprint: String
    public let isAdvanced: Bool

    public var source: AiCurveCardSource {
        switch origin {
        case "advanced_preset":
            return .advancedPreset
        case "factory":
            return .factoryV3
        default:
            return .local
        }
    }

    public func badgeLabel(localeIsZh: Bool) -> String {
        switch source {
        case .advancedPreset:
            return localeIsZh ? "高级 · 预设" : "Advanced · preset"
        case .factoryV3:
            return localeIsZh ? "工厂曲线" : "Factory"
        case .local:
            if isAdvanced {
                return localeIsZh ? "高级 · 自定义" : "Advanced · custom"
            }
            return localeIsZh ? "自建曲线" : "Custom"
        }
    }

    public func headerSubtitle(localeIsZh: Bool) -> String {
        let endMetric: String
        if let weight = targetWeightGrams, weight > 0 {
            let weightText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), weight)
            endMetric = "\(weightText) g"
        } else {
            let waterFallback = stages.reduce(0.0) { $0 + max(0.0, $1.waterMl) }
            let waterMl = max(1, Int((totalWaterLimitMl ?? waterFallback).rounded()))
            endMetric = "\(waterMl) mL"
        }
        return localeIsZh
            ? "\(temperatureC) °C · \(stageCount) 段 · \(endMetric)"
            : "\(temperatureC) °C · \(stageCount) stages · \(endMetric)"
    }

    public init(
        id: String,
        name: String,
        origin: String,
        temperatureC: Int,
        targetWeightGrams: Double?,
        stageCount: Int,
        totalWaterLimitMl: Double?,
        stages: [AiCurveCardStage],
        reason: String?,
        fingerprint: String,
        isAdvanced: Bool = false
    ) {
        self.id = id
        self.name = name
        self.origin = origin
        self.temperatureC = temperatureC
        self.targetWeightGrams = targetWeightGrams
        self.stageCount = stageCount
        self.totalWaterLimitMl = totalWaterLimitMl
        self.stages = stages
        self.reason = reason
        self.fingerprint = fingerprint
        self.isAdvanced = isAdvanced
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, origin, temperatureC, targetWeightGrams, stageCount, totalWaterLimitMl, stages, reason, fingerprint, isAdvanced
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        origin = try c.decode(String.self, forKey: .origin)
        temperatureC = try c.decode(Int.self, forKey: .temperatureC)
        targetWeightGrams = try c.decodeIfPresent(Double.self, forKey: .targetWeightGrams)
        stageCount = try c.decode(Int.self, forKey: .stageCount)
        totalWaterLimitMl = try c.decodeIfPresent(Double.self, forKey: .totalWaterLimitMl)
        stages = try c.decode([AiCurveCardStage].self, forKey: .stages)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        isAdvanced = try c.decodeIfPresent(Bool.self, forKey: .isAdvanced) ?? (origin == "advanced_preset")
    }

    public var description: String {
        "AiCurveRecommendationCard(id=\(id), origin=\(origin), advanced=\(isAdvanced), stages=\(stageCount))"
    }
}

/// Collects candidate curve summaries discovered via the `curves` read-only tool (`<= 100`)
/// and handles `present_curve_cards` (`<= 10`, `<= 12 KiB`, `writes: false`) with atomic
/// SHA-256 live fingerprint and `expectedOrigin` re-verification.
public actor AiCurveCardCollector {
    public static let maxCandidates = 100
    public static let maxPresentedCards = 10
    public static let maxArgumentBytes = 12 * 1_024
    public static let maxReasonChars = 200

    private struct CandidateEntry: Sendable {
        let summary: DomainReadOnlyQuery.CurveSummary
        let fingerprint: String
    }

    private var candidateOrder: [String] = []
    private var candidates: [String: CandidateEntry] = [:]
    private var presented: [AiCurveRecommendationCard] = []

    public init() {}

    /// Canonical expected `origin` for a curve ID:
    /// - `adv-preset-*` -> `"advanced_preset"`
    /// - `factory-v3-*` -> `"factory"`
    /// - `draft-*` / others -> `"local"`
    public static func expectedOrigin(forCurveId id: String) -> String {
        if DomainProposalTextPolicy.isValidAdvancedPresetCurveId(id) {
            return "advanced_preset"
        }
        if DomainProposalTextPolicy.isValidFactoryCurveId(id) {
            return "factory"
        }
        return "local"
    }

    /// Deterministic SHA-256 fingerprint over all visible & recipe attributes of a curve summary,
    /// covering full 1–20 stages on Schema 4 curves.
    public static func fingerprint(of summary: DomainReadOnlyQuery.CurveSummary) -> String {
        var payload: [String: Any] = [
            "id": summary.id,
            "name": summary.name,
            "origin": summary.origin,
            "temperatureC": summary.temperatureC,
            "targetWeightGrams": summary.targetWeightGrams ?? NSNull(),
            "stageCount": summary.stageCount,
        ]
        if summary.isAdvanced, let adv = summary.advancedRecipe {
            payload["isAdvanced"] = true
            payload["mode"] = "advanced"
            payload["advancedRecipe"] = [
                "schema": adv.schema,
                "controlMode": adv.controlMode,
                "requiresScale": adv.requiresScale,
                "weightCompensationGrams": adv.weightCompensationGrams,
                "totalSafetyWaterBudgetMl": adv.totalSafetyWaterBudgetMl,
                "stages": adv.stages.map { stage -> [String: Any] in
                    [
                        "index": stage.index,
                        "name": stage.name,
                        "action": stage.action,
                        "targetBar": stage.targetBar ?? NSNull(),
                        "targetMlPerSecond": stage.targetMlPerSecond ?? NSNull(),
                        "exitType": stage.exitType,
                        "exitWeightGrams": stage.exitWeightGrams ?? NSNull(),
                        "exitTimeSeconds": stage.exitTimeSeconds ?? NSNull(),
                        "exitWaterMl": stage.exitWaterMl ?? NSNull(),
                        "safetyTimeoutSeconds": stage.safetyTimeoutSeconds ?? NSNull(),
                        "safetyWaterMl": stage.safetyWaterMl ?? NSNull(),
                        "effectiveSafetyTimeoutSeconds": stage.effectiveSafetyTimeoutSeconds,
                        "effectiveSafetyWaterMl": stage.effectiveSafetyWaterMl,
                    ]
                },
            ] as [String: Any]
        } else if let recipe = summary.recipe {
            payload["recipe"] = [
                "totalWaterLimitMl": recipe.totalWaterLimitMl,
                "waterLimitSource": recipe.waterLimitSource,
                "pressureLogic": recipe.pressureLogic ?? NSNull(),
                "variableFlowLogic": recipe.variableFlowLogic ?? NSNull(),
                "firstSegmentFlowMode": recipe.firstSegmentFlowMode ?? NSNull(),
                "preinfusionSeconds": recipe.preinfusionSeconds ?? NSNull(),
                "firstDurationSeconds": recipe.firstDurationSeconds ?? NSNull(),
                "weightCompensationGrams": recipe.weightCompensationGrams ?? NSNull(),
                "stages": recipe.stages.map { stage -> [String: Any] in
                    [
                        "controlMode": stage.controlMode,
                        "target": stage.target ?? NSNull(),
                        "waterMl": stage.waterMl,
                    ]
                },
            ] as [String: Any]
        }
        let data = (try? JSONSerialization.data(
            withJSONObject: payload,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )) ?? Data()
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    public func reset() {
        candidateOrder.removeAll()
        candidates.removeAll()
        presented.removeAll()
    }

    public func candidateCount() -> Int {
        candidates.count
    }

    public func currentPresentedCards() -> [AiCurveRecommendationCard] {
        presented
    }

    /// Registers curve summaries returned by the `curves` tool into the bounded (`<= 100`) candidate pool.
    public func recordCandidates(_ summaries: [DomainReadOnlyQuery.CurveSummary]) {
        for summary in summaries {
            let entry = CandidateEntry(
                summary: summary,
                fingerprint: Self.fingerprint(of: summary)
            )
            if candidates[summary.id] == nil {
                if candidateOrder.count >= Self.maxCandidates {
                    let evicted = candidateOrder.removeFirst()
                    candidates.removeValue(forKey: evicted)
                }
                candidateOrder.append(summary.id)
            }
            candidates[summary.id] = entry
        }
    }

    /// Validates `present_curve_cards` arguments and atomically replaces the presented card list
    /// ONLY if every requested curve exists in the candidate pool, matches `expectedOrigin`, and
    /// matches its live fingerprint. Passing `{"cards": []}` atomically clears the displayed cards.
    public func present(
        argumentsJSON: String,
        verifyLiveSummary: @Sendable (String) async -> DomainReadOnlyQuery.CurveSummary?
    ) async -> String {
        guard argumentsJSON.utf8.count <= Self.maxArgumentBytes,
              let data = argumentsJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data, options: []),
              let root = parsed as? [String: Any],
              Set(root.keys) == Set(["cards"]),
              let rawCards = root["cards"] as? [Any] else {
            return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
        }

        if rawCards.isEmpty {
            presented = []
            return Self.responseJSON(status: "presented", count: 0, curveIds: [])
        }

        guard rawCards.count <= Self.maxPresentedCards else {
            return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
        }

        struct RequestedCard {
            let curveId: String
            let reason: String?
            let candidate: CandidateEntry
        }

        var requested: [RequestedCard] = []
        requested.reserveCapacity(rawCards.count)
        var seenIds: Set<String> = []

        for item in rawCards {
            guard let obj = item as? [String: Any] else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }
            let allowedKeys: Set<String> = ["curveId", "reason"]
            guard Set(obj.keys).isSubset(of: allowedKeys),
                  let curveId = obj["curveId"] as? String,
                  !curveId.isEmpty,
                  seenIds.insert(curveId).inserted else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }

            let reason: String?
            if let rawReason = obj["reason"], !(rawReason is NSNull) {
                guard let str = rawReason as? String else {
                    return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
                }
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    reason = nil
                } else {
                    guard DomainProposalTextPolicy.isSafeSingleLine(trimmed, maxChars: Self.maxReasonChars) else {
                        return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
                    }
                    reason = trimmed
                }
            } else {
                reason = nil
            }

            // Must have been observed from `curves` in this turn (prevents hallucinated IDs).
            guard let candidate = candidates[curveId] else {
                return Self.responseJSON(status: "invalid_arguments", count: presented.count, curveIds: presented.map(\.id))
            }
            requested.append(RequestedCard(curveId: curveId, reason: reason, candidate: candidate))
        }

        // Re-verify EVERY candidate's live origin and fingerprint before atomically replacing `presented`.
        var verifiedCards: [AiCurveRecommendationCard] = []
        verifiedCards.reserveCapacity(requested.count)
        for req in requested {
            guard let live = await verifyLiveSummary(req.curveId),
                  live.origin == Self.expectedOrigin(forCurveId: live.id) else {
                return Self.responseJSON(status: "stale_candidate", count: presented.count, curveIds: presented.map(\.id))
            }
            let liveFingerprint = Self.fingerprint(of: live)
            guard liveFingerprint == req.candidate.fingerprint else {
                return Self.responseJSON(status: "stale_candidate", count: presented.count, curveIds: presented.map(\.id))
            }

            let stages: [AiCurveCardStage]
            let totalWaterLimitMl: Double?
            if live.isAdvanced, let adv = live.advancedRecipe {
                stages = adv.stages.map { st in
                    let mode: String
                    if st.action == AdvancedCurveProfile.StageAction.flow.wireKey {
                        mode = "flow"
                    } else if st.action == AdvancedCurveProfile.StageAction.bloom.wireKey {
                        mode = "bloom"
                    } else {
                        mode = "pressure"
                    }
                    let target = st.action == AdvancedCurveProfile.StageAction.bloom.wireKey
                        ? nil
                        : (st.targetBar ?? st.targetMlPerSecond)
                    let exitVal: Double? = st.exitWeightGrams
                        ?? st.exitTimeSeconds.map(Double.init)
                        ?? st.exitWaterMl
                    let waterMl = st.exitWaterMl ?? Double(st.effectiveSafetyWaterMl)
                    return AiCurveCardStage(
                        controlMode: mode,
                        target: target,
                        waterMl: waterMl,
                        name: st.name.isEmpty ? nil : st.name,
                        action: st.action,
                        exitType: st.exitType,
                        exitValue: exitVal,
                        effectiveSafetyTimeoutSeconds: st.effectiveSafetyTimeoutSeconds,
                        effectiveSafetyWaterMl: st.effectiveSafetyWaterMl,
                        safetyTimeoutSeconds: st.safetyTimeoutSeconds,
                        safetyWaterMl: st.safetyWaterMl
                    )
                }
                totalWaterLimitMl = Double(adv.totalSafetyWaterBudgetMl)
            } else {
                stages = (live.recipe?.stages ?? []).map {
                    AiCurveCardStage(controlMode: $0.controlMode, target: $0.target, waterMl: $0.waterMl)
                }
                totalWaterLimitMl = live.recipe?.totalWaterLimitMl
            }

            verifiedCards.append(
                AiCurveRecommendationCard(
                    id: live.id,
                    name: live.name,
                    origin: live.origin,
                    temperatureC: live.temperatureC,
                    targetWeightGrams: live.targetWeightGrams,
                    stageCount: live.stageCount,
                    totalWaterLimitMl: totalWaterLimitMl,
                    stages: stages,
                    reason: req.reason,
                    fingerprint: liveFingerprint,
                    isAdvanced: live.isAdvanced
                )
            )
        }

        // Atomic replace only after 100% of cards verified.
        presented = verifiedCards
        return Self.responseJSON(status: "presented", count: verifiedCards.count, curveIds: verifiedCards.map(\.id))
    }

    private static func responseJSON(status: String, count: Int, curveIds: [String]) -> String {
        let obj: [String: Any] = [
            "status": status,
            "count": count,
            "curveIds": curveIds,
            "writes": false,
            "dataOnly": true,
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: obj,
            options: [.sortedKeys, .withoutEscapingSlashes]
        ),
              let text = String(data: data, encoding: .utf8) else {
            return #"{"count":0,"curveIds":[],"dataOnly":true,"status":"unavailable","writes":false}"#
        }
        return text
    }
}
