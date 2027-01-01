import Foundation
import HoyiData
import HoyiProtocol

/// Centralized upstream-aligned bilingual (`zh-Hans` / `en`) copy and disclosure policy
/// for `AdvancedCurveEditorView`, `CustomCurveEditorView`, and `CurvesM1PickerView`.
///
/// Design invariants:
/// - Natural human-friendly phrasing aligned with `advanced_weight_curves.xml` (no jargon like
///   "停止累计液重", "安全护栏", or "控制方式").
/// - Preserves compact `HoyiNumericStepperRow` controls (no giant dot-matrix target readout inside editor).
/// - Auto-expands final-stage safety fallback whenever `compensationHundredthsGram != 0` so validation
///   failures (`compensation >= finalWeight`) are never trapped behind a collapsed panel.
public enum AdvancedCurveEditorCopyPolicy: Sendable {
    // MARK: - Unified Mode Switch Capsule & Secondary Pills

    public static func modeTraditional(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_mode_traditional", language: language)
    }

    public static func modeAdvanced(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_mode_advanced", language: language)
    }

    public static func uncategorizedLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_uncategorized", language: language)
    }

    public static func applyTemplateMenuLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_apply_template_pill", language: language)
    }

    public static func appOnlyBadge(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_app_only_badge", language: language)
    }

    public static func appOnlyBadgeWithInfo(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_app_only_pill", language: language)
    }

    public static func appOnlyExplanationTitle(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_app_only_title", language: language)
    }

    public static func appOnlyExplanationBody(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_app_only_body", language: language)
    }

    public static func leverBlockedHint(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_lever_blocked_hint", language: language)
    }

    public static func templateReplaceConfirmTitle(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_template_replace_title", language: language)
    }

    public static func templateReplaceConfirmMessage(templateName: String, language: AppLanguage) -> String {
        HoyiV011Strings.format("curve_editor_template_replace_message", language: language, templateName)
    }

    public static func templateReplaceConfirmAction(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_template_replace_confirm", language: language)
    }

    // MARK: - 2×2 Summary Bento

    public static func bentoTemperatureLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bento_temperature", language: language)
    }

    public static func bentoSingleTempHardwareNote(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bento_single_temp_note", language: language)
    }

    public static func bentoStageCountLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bento_stage_count", language: language)
    }

    public static func bentoStageCountValue(
        count: Int,
        maxStages: Int = AdvancedCurveProfile.maxStages
    ) -> String {
        "\(count) / \(maxStages)"
    }

    public static func bentoCutModeLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bento_cut_mode", language: language)
    }

    public static func bentoCutModeValue(profile: AdvancedCurveProfile, language: AppLanguage) -> String {
        profile.requiresScale
            ? HoyiV011Strings.string("curve_editor_cut_mode_weight_first", language: language)
            : HoyiV011Strings.string("curve_editor_cut_mode_time_water", language: language)
    }

    public static func bentoShotTargetLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bento_shot_target", language: language)
    }

    public static func bentoShotTargetValue(profile: AdvancedCurveProfile, language: AppLanguage) -> String {
        if profile.finalTargetWeightHundredthsGram > 0 {
            return "\(formatGramsCompact(hundredthsGram: profile.finalTargetWeightHundredthsGram)) g"
        }
        guard let last = profile.stages.last else { return "—" }
        switch last.exitType {
        case .weight:
            return "\(formatGramsCompact(hundredthsGram: last.exitValue)) g"
        case .time:
            return HoyiV011Strings.format("curve_editor_target_final_time", language: language, last.exitValue)
        case .water:
            return HoyiV011Strings.format("curve_editor_target_final_water", language: language, last.exitValue / 10)
        }
    }

    // MARK: - Stage Card Header & Actions

    public static func stageHeader(index: Int, total: Int, language: AppLanguage) -> String {
        HoyiV011Strings.format("curve_editor_stage_header", language: language, index + 1, total)
    }

    public static func duplicateStageLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_duplicate_stage", language: language)
    }

    public static func deleteStageLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_delete_stage", language: language)
    }

    public static func stageActionSectionLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_stage_action_label", language: language)
    }

    public static func stageActionCapsuleTitle(
        _ action: AdvancedCurveProfile.StageAction,
        language: AppLanguage
    ) -> String {
        switch action {
        case .pressureConstant:
            return HoyiV011Strings.string("curve_editor_action_pressure_constant", language: language)
        case .pressureFollow:
            return HoyiV011Strings.string("curve_editor_action_pressure_follow", language: language)
        case .flow:
            return HoyiV011Strings.string("curve_editor_action_flow", language: language)
        case .bloom:
            return HoyiV011Strings.string("curve_editor_action_bloom", language: language)
        }
    }

    public static func stageActionMetaExplanation(
        _ action: AdvancedCurveProfile.StageAction,
        language: AppLanguage
    ) -> String {
        switch action {
        case .pressureConstant:
            return HoyiV011Strings.string("curve_editor_action_meta_pressure_constant", language: language)
        case .pressureFollow:
            return HoyiV011Strings.string("curve_editor_action_meta_pressure_follow", language: language)
        case .flow:
            return HoyiV011Strings.string("curve_editor_action_meta_flow", language: language)
        case .bloom:
            return HoyiV011Strings.string("curve_editor_action_meta_bloom", language: language)
        }
    }

    // MARK: - Target Section (Compact Stepper Labels & Range Pills)

    public static func targetValueLabel(
        for action: AdvancedCurveProfile.StageAction,
        language: AppLanguage
    ) -> String {
        switch action {
        case .pressureConstant, .pressureFollow:
            return HoyiV011Strings.string("curve_editor_target_pressure", language: language)
        case .flow:
            return HoyiV011Strings.string("curve_editor_target_flow", language: language)
        case .bloom:
            return HoyiV011Strings.string("curve_editor_target_bloom_paused", language: language)
        }
    }

    public static func targetRangePill(
        for action: AdvancedCurveProfile.StageAction,
        language: AppLanguage
    ) -> String {
        switch action {
        case .pressureConstant, .pressureFollow:
            return "1.0–12.0 bar"
        case .flow:
            return "1.0–10.0 mL/s"
        case .bloom:
            return HoyiV011Strings.string("curve_editor_target_bloom_paused", language: language)
        }
    }

    public static func bloomNoticeText(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_bloom_notice", language: language)
    }

    // MARK: - Cut / End Condition Section & Context Hints

    public static func exitConditionHeader(isFinalStage: Bool, language: AppLanguage) -> String {
        isFinalStage
            ? HoyiV011Strings.string("curve_editor_exit_header_final", language: language)
            : HoyiV011Strings.string("curve_editor_exit_header_next", language: language)
    }

    public static func exitTypeCapsuleLabel(
        _ exitType: AdvancedCurveProfile.ExitConditionType,
        language: AppLanguage
    ) -> String {
        switch exitType {
        case .weight:
            return HoyiV011Strings.string("curve_editor_exit_type_weight", language: language)
        case .time:
            return HoyiV011Strings.string("curve_editor_exit_type_time", language: language)
        case .water:
            return HoyiV011Strings.string("curve_editor_exit_type_water", language: language)
        }
    }

    public static func exitValueStepperLabel(
        action: AdvancedCurveProfile.StageAction,
        exitType: AdvancedCurveProfile.ExitConditionType,
        isFinalStage: Bool,
        language: AppLanguage
    ) -> String {
        switch exitType {
        case .weight:
            return isFinalStage
                ? HoyiV011Strings.string("curve_editor_stepper_stop_target", language: language)
                : HoyiV011Strings.string("curve_editor_stepper_cumulative_weight", language: language)
        case .time:
            return action.isBloom
                ? HoyiV011Strings.string("curve_editor_stepper_bloom_duration", language: language)
                : HoyiV011Strings.string("curve_editor_stepper_duration", language: language)
        case .water:
            return HoyiV011Strings.string("curve_editor_stepper_stage_water", language: language)
        }
    }

    public static func exitContextHint(
        stage: AdvancedCurveProfile.Stage,
        isFinalStage: Bool,
        previousWeightExitHundredthsGram: Int,
        language: AppLanguage
    ) -> String? {
        guard stage.exitType == .weight else { return nil }
        if isFinalStage {
            return HoyiV011Strings.string("curve_editor_hint_final_weight", language: language)
        }
        if stage.exitValue <= AdvancedCurveProfile.firstDropMaxHundredthsGram {
            return HoyiV011Strings.string("curve_editor_hint_first_drop", language: language)
        }
        if previousWeightExitHundredthsGram > 0 {
            let minFloor = previousWeightExitHundredthsGram + AdvancedCurveProfile.minWeightExitHundredthsGram
            let floorText = formatGramsCompact(hundredthsGram: minFloor)
            return HoyiV011Strings.format("curve_editor_hint_monotonic_floor", language: language, floorText)
        }
        return nil
    }

    // MARK: - Single-Line Collapsible Safety Fallback & Non-Zero Compensation Disclosure

    /// Returns `true` whenever `isFinalStage && compensationHundredthsGram != 0` so legacy or imported
    /// curves carrying non-zero final weight offset automatically reveal the compensation stepper.
    public static func shouldAutoExpandSafetySection(
        stage: AdvancedCurveProfile.Stage,
        isFinalStage: Bool,
        compensationHundredthsGram: Int
    ) -> Bool {
        _ = stage
        return isFinalStage && compensationHundredthsGram != 0
    }

    public static func safetyFallbackSummaryLine(
        effectiveTimeoutSeconds: Int,
        effectiveWaterMl: Int,
        hasManualOverride: Bool,
        isFinalStage: Bool,
        exitType: AdvancedCurveProfile.ExitConditionType,
        compensationHundredthsGram: Int,
        language: AppLanguage
    ) -> String {
        let showCompensation = isFinalStage && compensationHundredthsGram != 0
        let isAdjusted = hasManualOverride || (showCompensation && exitType == .weight) || showCompensation
        let status = isAdjusted
            ? HoyiV011Strings.string("curve_editor_safety_status_adjusted", language: language)
            : HoyiV011Strings.string("curve_editor_safety_status_auto", language: language)

        if showCompensation {
            let sign = compensationHundredthsGram > 0 ? "+" : ""
            let compText = "\(sign)\(formatGramsCompact(hundredthsGram: compensationHundredthsGram))g"
            return HoyiV011Strings.format(
                "curve_editor_safety_summary_with_comp",
                language: language,
                effectiveTimeoutSeconds,
                effectiveWaterMl,
                compText,
                status
            )
        }
        return HoyiV011Strings.format(
            "curve_editor_safety_summary",
            language: language,
            effectiveTimeoutSeconds,
            effectiveWaterMl,
            status
        )
    }

    public static func safetyTimeoutStepperLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_safety_timeout_label", language: language)
    }

    public static func safetyWaterStepperLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_safety_water_label", language: language)
    }

    public static func safetyResetAutoLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_safety_reset_auto", language: language)
    }

    public static func finalCompensationStepperLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_final_compensation_label", language: language)
    }

    // MARK: - Bottom Action Bar

    public static func saveButtonLabel(isCreating: Bool, language: AppLanguage) -> String {
        isCreating
            ? HoyiV011Strings.string("curve_editor_action_create", language: language)
            : HoyiV011Strings.string("curve_editor_action_save", language: language)
    }

    public static func saveAndUseButtonLabel(language: AppLanguage) -> String {
        HoyiV011Strings.string("curve_editor_action_save_and_use", language: language)
    }

    // MARK: - Internal Formatting

    private static func formatGramsCompact(hundredthsGram: Int) -> String {
        let sign = hundredthsGram < 0 ? "-" : ""
        let absVal = abs(hundredthsGram)
        let grams = Double(absVal) / 100.0
        if absVal % 100 == 0 {
            return "\(sign)\(absVal / 100)"
        }
        return "\(sign)" + String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), grams)
    }
}
