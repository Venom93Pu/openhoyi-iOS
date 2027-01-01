import Foundation
import HoyiData
import HoyiProtocol

/// Canonical category pill ordering for the Curves library (`all -> advanced -> sequence -> dark -> medium -> light -> super`).
/// `.advanced` matches both built-in `adv-preset-*` templates and user Schema 4 curves without
/// disturbing their roast-level categories (`dark` / `medium` / `light` / `super`).
public enum CurveCategoryFilter: String, CaseIterable, Equatable, Hashable, Identifiable, Sendable {
    case all = "all"
    case advanced = "advanced"
    case sequence = "sequence"
    case dark = "dark"
    case medium = "medium"
    case light = "light"
    case `super` = "super"

    public var id: String { rawValue }

    public var localizationKey: String {
        switch self {
        case .all: return "curve_category_all"
        case .advanced: return "curve_category_advanced"
        case .sequence: return "curve_category_sequence"
        case .dark: return "curve_category_dark"
        case .medium: return "curve_category_medium"
        case .light: return "curve_category_light"
        case .super: return "curve_category_super"
        }
    }

    /// Underlying Chinese roast/category label used in `CurveLibraryItem.category`, when applicable.
    public var canonicalCategoryName: String? {
        switch self {
        case .all, .advanced: return nil
        case .sequence: return CurveSequenceStore.categoryKey
        case .dark: return "深烘"
        case .medium: return "中烘"
        case .light: return "浅烘"
        case .super: return "超萃"
        }
    }

    public func label(language: AppLanguage) -> String {
        HoyiV010Strings.string(localizationKey, language: language)
    }

    public func matches(_ item: CurveLibraryItem) -> Bool {
        switch self {
        case .all:
            return true
        case .advanced:
            return item.isAdvancedCurve
        case .sequence:
            return item.sequenceDocument != nil || item.category == CurveSequenceStore.categoryKey
        case .dark:
            return item.category == "深烘" || item.factoryCurve?.category == "dark"
        case .medium:
            return item.category == "中烘" || item.factoryCurve?.category == "medium"
        case .light:
            return item.category == "浅烘" || item.factoryCurve?.category == "light"
        case .super:
            return item.category == "超萃" || item.factoryCurve?.category == "super"
        }
    }
}

/// Visual badge classification for library rows, detail headers, and home recipe pills.
public enum CurveLibraryModeBadge: String, Equatable, Hashable, Sendable {
    case advancedPreset
    case advancedCustom
    case sequencePreset
    case sequenceCustom
    case custom
    case factory

    public func label(language: AppLanguage) -> String {
        switch self {
        case .advancedPreset:
            return HoyiV010Strings.string("curve_badge_advanced_preset", language: language)
        case .advancedCustom:
            return HoyiV010Strings.string("curve_badge_advanced_custom", language: language)
        case .sequencePreset:
            return HoyiV010Strings.string("curve_badge_sequence_preset", language: language)
        case .sequenceCustom:
            return HoyiV010Strings.string("curve_badge_sequence_custom", language: language)
        case .custom:
            return HoyiV010Strings.string("curve_badge_custom", language: language)
        case .factory:
            return HoyiV010Strings.string("curve_badge_factory", language: language)
        }
    }
}

/// Compact recipe presentation metadata consumed by Home hero cards, library detail sheets,
/// and curve share previews across traditional and Schema 4 advanced curves.
public struct CurveRecipePresentation: Equatable, Hashable, Sendable {
    public let temperatureC: Int
    public let stageCount: Int
    public let targetWeightHundredthsGram: Int
    public let totalWaterBudgetMl: Int
    public let isAdvanced: Bool
    public let isBuiltInAdvancedPreset: Bool
    public let isMixedMode: Bool
    public let isPressurePrimary: Bool
    public let hasFlow: Bool
    public let hasBloom: Bool
    public let requiresScale: Bool

    public init(
        temperatureC: Int,
        stageCount: Int,
        targetWeightHundredthsGram: Int,
        totalWaterBudgetMl: Int,
        isAdvanced: Bool,
        isBuiltInAdvancedPreset: Bool,
        isMixedMode: Bool,
        isPressurePrimary: Bool,
        hasFlow: Bool,
        hasBloom: Bool,
        requiresScale: Bool
    ) {
        self.temperatureC = temperatureC
        self.stageCount = stageCount
        self.targetWeightHundredthsGram = targetWeightHundredthsGram
        self.totalWaterBudgetMl = totalWaterBudgetMl
        self.isAdvanced = isAdvanced
        self.isBuiltInAdvancedPreset = isBuiltInAdvancedPreset
        self.isMixedMode = isMixedMode
        self.isPressurePrimary = isPressurePrimary
        self.hasFlow = hasFlow
        self.hasBloom = hasBloom
        self.requiresScale = requiresScale
    }

    public func modeLabel(language: AppLanguage) -> String {
        if isMixedMode {
            return HoyiV010Strings.string("curve_mode_mixed_label", language: language)
        }
        if hasFlow && !isPressurePrimary {
            return HoyiV010Strings.string("curve_mode_flow_label", language: language)
        }
        if isPressurePrimary {
            return HoyiV010Strings.string("curve_mode_pressure_label", language: language)
        }
        return HoyiV010Strings.string("curve_mode_bloom_label", language: language)
    }

    public func headerSubtitle(language: AppLanguage) -> String {
        let stagesText = stageCount == 1
            ? HoyiV010Strings.string("curve_stage_single", language: language)
            : HoyiV010Strings.format("curve_stage_count_format", language: language, stageCount)
        let targetOrWater: String
        if targetWeightHundredthsGram > 0 {
            targetOrWater = "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: targetWeightHundredthsGram)) g"
        } else {
            targetOrWater = "\(totalWaterBudgetMl) mL"
        }
        return "\(temperatureC) °C · \(stagesText) · \(targetOrWater)"
    }
}

/// Pure filtering, custom-ownership separation, bilingual 5+ stage row summarization,
/// and mode badge helpers for `CurveLibraryItem` and `AdvancedCurveProfile`.
public enum CurveLibraryFilterPolicy: Sendable {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Returns `true` strictly for user-authored custom curves (`draft-*`) and user-editable
    /// sequences (`seq-*`). Explicitly excludes all built-in `adv-preset-*` templates,
    /// read-only `seq-preset-*` sequences, and factory curves.
    public static func isUserCustom(_ item: CurveLibraryItem) -> Bool {
        if let custom = item.customDocument {
            return !item.isBuiltInAdvancedPreset && !custom.isBuiltInPreset
        }
        if let sequence = item.sequenceDocument {
            return sequence.isUserEditable
        }
        return false
    }

    /// Filters library items by category, optional `customOnly` toggle, and free-text query.
    public static func filter(
        _ items: [CurveLibraryItem],
        category: CurveCategoryFilter = .all,
        customOnly: Bool = false,
        query: String = ""
    ) -> [CurveLibraryItem] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        return items.filter { item in
            guard category.matches(item) else { return false }
            if customOnly && !isUserCustom(item) {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            return matchesQuery(item, lowercasedQuery: trimmed)
        }
    }

    /// Classifies an item's origin/mode badge for consistent display across list & detail screens.
    public static func modeBadge(for item: CurveLibraryItem) -> CurveLibraryModeBadge {
        if item.isBuiltInAdvancedPreset {
            return .advancedPreset
        }
        if item.isAdvancedCurve {
            return .advancedCustom
        }
        if let sequence = item.sequenceDocument {
            return sequence.isUserEditable ? .sequenceCustom : .sequencePreset
        }
        if item.customDocument != nil {
            return .custom
        }
        return .factory
    }

    public static func modeBadgeText(for item: CurveLibraryItem, language: AppLanguage) -> String {
        modeBadge(for: item).label(language: language)
    }

    /// Localized display name for an item (translates built-in `adv-preset-*` names cleanly).
    public static func displayName(for item: CurveLibraryItem, language: AppLanguage) -> String {
        if item.isBuiltInAdvancedPreset, let spec = AdvancedCurveCatalog.template(for: item.id) {
            return spec.name(localeIsZh: language == .chinese)
        }
        return item.name
    }

    /// Short control-mode token used in compact 5+ stage row summaries (`压/流` / `P/F`,
    /// `变流` / `Flow`, `变压` / `Pressure`, `闷蒸` / `Bloom`). Zero Chinese leakage in English.
    public static func shortControlModeToken(
        for profile: AdvancedCurveProfile,
        language: AppLanguage
    ) -> String {
        if profile.isMixedMode {
            return HoyiV010Strings.string("curve_summary_short_mixed", language: language)
        }
        if profile.hasFlow && !profile.hasPressure {
            return HoyiV010Strings.string("curve_summary_short_flow", language: language)
        }
        if profile.hasPressure {
            return HoyiV010Strings.string("curve_summary_short_pressure", language: language)
        }
        return HoyiV010Strings.string("curve_summary_short_bloom", language: language)
    }

    /// Full human-friendly control-mode label (`压流混搭` / `Pressure + Flow`, `流量模式` / `Flow mode`,
    /// `压力模式` / `Pressure mode`, `闷蒸模式` / `Bloom mode`). Never emits raw/debug labels.
    public static func controlModeLabel(
        for profile: AdvancedCurveProfile,
        language: AppLanguage
    ) -> String {
        if profile.isMixedMode {
            return HoyiV010Strings.string("curve_mode_mixed_label", language: language)
        }
        if profile.hasFlow && !profile.hasPressure {
            return HoyiV010Strings.string("curve_mode_flow_label", language: language)
        }
        if profile.hasPressure {
            return HoyiV010Strings.string("curve_mode_pressure_label", language: language)
        }
        return HoyiV010Strings.string("curve_mode_bloom_label", language: language)
    }

    public static func stageActionLabel(
        _ action: AdvancedCurveProfile.StageAction,
        language: AppLanguage
    ) -> String {
        switch action {
        case .pressureConstant:
            return HoyiV010Strings.string("curve_mode_pressure_constant", language: language)
        case .pressureFollow:
            return HoyiV010Strings.string("curve_mode_pressure_follow", language: language)
        case .flow:
            return HoyiV010Strings.string("curve_mode_flow", language: language)
        case .bloom:
            return HoyiV010Strings.string("curve_mode_bloom_soak", language: language)
        }
    }

    /// Builds a clean bilingual row subtitle for an `AdvancedCurveProfile`.
    /// - `>= 5` stages: compact summary (`93°C · 6 段 · 压/流 · 42 g` / `93°C · 6 stages · P/F · 42 g`,
    ///   appending localized bloom marker when bloom stages are present alongside non-bloom stages).
    /// - `1...4` stages: concise stage-by-stage targets (`93°C · 2.0 → 9.0 → 6.0 bar · 1.5 mL/s · 36 g`),
    ///   strictly localized with zero Chinese characters in English mode.
    public static func rowSummary(
        for profile: AdvancedCurveProfile,
        temperatureC: Int,
        language: AppLanguage
    ) -> String {
        let targetOrBudget: String
        if profile.finalTargetWeightHundredthsGram > 0 {
            targetOrBudget = "\(formatGramsCompact(hundredthsGram: profile.finalTargetWeightHundredthsGram)) g"
        } else {
            targetOrBudget = "\(profile.totalSafetyWaterBudgetMl) mL"
        }

        if profile.stages.count >= 5 {
            let stagesText = HoyiV010Strings.format(
                "curve_stage_count_format",
                language: language,
                profile.stages.count
            )
            let shortMode = shortControlModeToken(for: profile, language: language)
            var parts: [String] = ["\(temperatureC)°C", stagesText, shortMode]
            if profile.hasBloom && (profile.hasPressure || profile.hasFlow) {
                parts.append(HoyiV010Strings.string("curve_summary_short_bloom", language: language))
            }
            parts.append(targetOrBudget)
            return parts.joined(separator: " · ")
        }

        let stageTokens = profile.stages.map { stage -> String in
            switch stage.action {
            case .pressureConstant, .pressureFollow:
                return "\(formatTenths(stage.targetTenths)) bar"
            case .flow:
                return "\(formatTenths(stage.targetTenths)) mL/s"
            case .bloom:
                let bloomWord = HoyiV010Strings.string("curve_mode_bloom", language: language)
                return "\(bloomWord) \(stage.exitValue)s"
            }
        }
        return "\(temperatureC)°C · \(stageTokens.joined(separator: " → ")) · \(targetOrBudget)"
    }

    public static func rowSummary(
        for document: CustomCurveDocument,
        language: AppLanguage
    ) -> String {
        if let advanced = document.advancedProfile {
            return rowSummary(for: advanced, temperatureC: document.temperatureC, language: language)
        }
        let stageCount = document.stages.count
        let stagesText = stageCount == 1
            ? HoyiV010Strings.string("curve_stage_single", language: language)
            : HoyiV010Strings.format("curve_stage_count_format", language: language, stageCount)
        let modeText: String
        let hasFlow = document.stages.indices.contains { document.isFlowStage(index: $0) } || document.controlMode == .flowRaw
        let hasPressure = document.stages.indices.contains { !document.isFlowStage(index: $0) } && document.controlMode != .flowRaw
        if hasFlow && hasPressure {
            modeText = HoyiV010Strings.string("curve_summary_short_mixed", language: language)
        } else if hasFlow {
            modeText = HoyiV010Strings.string("curve_summary_short_flow", language: language)
        } else {
            modeText = HoyiV010Strings.string("curve_summary_short_pressure", language: language)
        }
        let endText: String
        if document.targetHundredthsGram > 0 {
            endText = "\(formatGramsCompact(hundredthsGram: document.targetHundredthsGram)) g"
        } else {
            let waterMl = document.totalWaterLimitMl ?? max((document.assignedWaterTenthsMl + 9) / 10, 1)
            endText = "\(waterMl) mL"
        }
        return "\(document.temperatureC)°C · \(stagesText) · \(modeText) · \(endText)"
    }

    /// Resolves unified recipe summary metrics for Home & Curves detail headers.
    public static func recipePresentation(for document: CustomCurveDocument) -> CurveRecipePresentation {
        if let adv = document.advancedProfile {
            return CurveRecipePresentation(
                temperatureC: document.temperatureC,
                stageCount: adv.stages.count,
                targetWeightHundredthsGram: adv.finalTargetWeightHundredthsGram,
                totalWaterBudgetMl: adv.totalSafetyWaterBudgetMl,
                isAdvanced: true,
                isBuiltInAdvancedPreset: document.isBuiltInPreset,
                isMixedMode: adv.isMixedMode,
                isPressurePrimary: !(adv.hasFlow && !adv.hasPressure) && adv.hasPressure,
                hasFlow: adv.hasFlow,
                hasBloom: adv.hasBloom,
                requiresScale: adv.requiresScale
            )
        }
        let hasFlow = document.controlMode == .flowRaw
            || document.stages.indices.contains { document.isFlowStage(index: $0) }
        let hasPressure = document.controlMode != .flowRaw
            && document.stages.indices.contains { !document.isFlowStage(index: $0) }
        let waterBudget = document.totalWaterLimitMl ?? max((document.assignedWaterTenthsMl + 9) / 10, 1)
        return CurveRecipePresentation(
            temperatureC: document.temperatureC,
            stageCount: document.stages.count,
            targetWeightHundredthsGram: document.targetHundredthsGram,
            totalWaterBudgetMl: waterBudget,
            isAdvanced: false,
            isBuiltInAdvancedPreset: false,
            isMixedMode: hasFlow && hasPressure,
            isPressurePrimary: hasPressure || !hasFlow,
            hasFlow: hasFlow,
            hasBloom: (document.configuration?.preinfusionSeconds ?? 0) > 0,
            requiresScale: false
        )
    }

    /// Formats a localized exit-condition description for any stage (distinguishing final-stage
    /// "Stop at" vs intermediate-stage "Cut at").
    public static func stageExitText(
        stage: AdvancedCurveProfile.Stage,
        isFinalStage: Bool,
        language: AppLanguage
    ) -> String {
        switch stage.exitType {
        case .weight:
            let grams = formatGramsCompact(hundredthsGram: stage.exitValue)
            return HoyiV010Strings.format(
                isFinalStage ? "curve_stage_stop_weight" : "curve_stage_cut_weight",
                language: language,
                grams
            )
        case .time:
            return HoyiV010Strings.format("curve_stage_cut_time", language: language, stage.exitValue)
        case .water:
            let ml = formatTenthsCompact(stage.exitValue)
            return HoyiV010Strings.format(
                isFinalStage ? "curve_stage_stop_water" : "curve_stage_cut_water",
                language: language,
                ml
            )
        }
    }

    /// Formats full per-stage bilingual detail lines for curve details and share previews (1–20 stages).
    public static func stageDetailLines(
        for profile: AdvancedCurveProfile,
        language: AppLanguage,
        includeSafetyGuard: Bool = false
    ) -> [String] {
        profile.stages.enumerated().map { idx, stage in
            let isFinal = idx + 1 == profile.stages.count
            let numberPrefix = "#\(idx + 1)"
            let trimmedName = stage.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = trimmedName.isEmpty ? numberPrefix : "\(numberPrefix) \(trimmedName)"
            let actionText: String
            switch stage.action {
            case .pressureConstant, .pressureFollow:
                let mode = stageActionLabel(stage.action, language: language)
                actionText = "\(mode) \(formatTenths(stage.targetTenths)) bar"
            case .flow:
                let mode = stageActionLabel(stage.action, language: language)
                actionText = "\(mode) \(formatTenths(stage.targetTenths)) mL/s"
            case .bloom:
                actionText = stageActionLabel(.bloom, language: language)
            }
            let exitText = stageExitText(stage: stage, isFinalStage: isFinal, language: language)
            var segments = [title, actionText, exitText]
            if includeSafetyGuard || stage.safetyTimeoutSeconds != nil || stage.safetyWaterMl != nil {
                let guardText = HoyiV010Strings.format(
                    "curve_stage_safety_guard",
                    language: language,
                    profile.effectiveSafetyTimeoutSeconds(at: idx),
                    profile.effectiveSafetyWaterMl(at: idx)
                )
                segments.append(guardText)
            }
            return segments.joined(separator: " · ")
        }
    }

    // MARK: - Compact POSIX Formatters

    public static func formatGramsCompact(hundredthsGram: Int) -> String {
        if hundredthsGram % 100 == 0 {
            return "\(hundredthsGram / 100)"
        }
        return String(format: "%.1f", locale: posix, Double(hundredthsGram) / 100.0)
    }

    public static func formatTenths(_ tenths: Int) -> String {
        String(format: "%.1f", locale: posix, Double(tenths) / 10.0)
    }

    public static func formatTenthsCompact(_ tenths: Int) -> String {
        if tenths % 10 == 0 {
            return "\(tenths / 10)"
        }
        return formatTenths(tenths)
    }

    private static func matchesQuery(_ item: CurveLibraryItem, lowercasedQuery: String) -> Bool {
        if item.name.lowercased().contains(lowercasedQuery)
            || item.id.lowercased().contains(lowercasedQuery)
            || item.category.lowercased().contains(lowercasedQuery) {
            return true
        }
        if let tips = item.factoryCurve?.tips, tips.lowercased().contains(lowercasedQuery) {
            return true
        }
        if let note = item.sequenceDocument?.brewNote, note.lowercased().contains(lowercasedQuery) {
            return true
        }
        if let spec = AdvancedCurveCatalog.template(for: item.id) {
            if spec.nameZh.lowercased().contains(lowercasedQuery)
                || spec.nameEn.lowercased().contains(lowercasedQuery)
                || spec.shortNameZh.lowercased().contains(lowercasedQuery)
                || spec.shortNameEn.lowercased().contains(lowercasedQuery) {
                return true
            }
        }
        if let stages = item.customDocument?.advancedProfile?.stages,
           stages.contains(where: { $0.name.lowercased().contains(lowercasedQuery) }) {
            return true
        }
        return false
    }
}
