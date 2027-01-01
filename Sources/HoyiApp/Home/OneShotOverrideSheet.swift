import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// In-place Home sheet for single-shot brew parameter overrides (temperature, target weight / brew ratio,
/// temporary BBW disable, and adaptive predictive stop).
///
/// Safety & layout invariants:
/// - Explicitly states this applies ONLY to App-initiated starts; physical left-lever shots are unaffected.
/// - Factory curves are strictly read-only ("同步写回模板" is hidden unless active curve is editable custom).
/// - All numeric editors use `HoyiNumericStepperRow`; all numeric/ID strings use `Text(verbatim:)`.
/// - Zero `LazyVGrid` (uses non-lazy `VStack`/`HStack`), all touch targets `>= 48×48pt`, `.hoyiTypeBoundary()`.
struct OneShotOverrideSheet: View {
    @Bindable var store: AppShellStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var temperatureC: Int
    @State private var targetTenthsGram: Int
    @State private var selectedRatio: Double?
    @State private var disableBBW: Bool
    @State private var predictiveEnabled: Bool
    @State private var isWritingTemplate: Bool = false
    @State private var inlineErrorMessage: String?
    @State private var hapticTrigger: Int = 0

    private let curveId: String
    private let curveName: String
    private let baseTemperatureC: Int
    private let baseTargetHundredthsGram: Int
    private let canWriteBackTemplate: Bool
    private let linkedDoseGrams: Double
    private let linkedDoseBeanName: String?
    private let activeAdvancedDocument: CustomCurveDocument?
    private let advancedFinalWeightBounds: ClosedRange<Int>?
    private let advancedPriorWeightCutHundredthsGram: Int

    private var isAdvancedCurve: Bool {
        activeAdvancedDocument != nil
    }

    private var weightStepperRangeTenths: ClosedRange<Int> {
        if let bounds = advancedFinalWeightBounds {
            let lower = max(5, (bounds.lowerBound + 9) / 10)
            let upper = max(lower, bounds.upperBound / 10)
            return lower...upper
        }
        return 50...2_000
    }

    init(store: AppShellStore) {
        self.store = store
        let id = store.activeCurveId ?? ""
        let localizedName = store.activeCurveItem.map {
            CurveLibraryFilterPolicy.displayName(for: $0, language: store.language)
        } ?? store.activeCurveDisplayName ?? ""
        let baseTemp = store.activeCurveTemperatureC ?? 93
        let baseTarget = store.baseActiveCurveTargetHundredthsGram
        let existing = store.activeOneShotOverrideForCurrentCurve
        let dose = existing?.effectiveDoseGrams ?? store.currentDefaultDoseGrams
        let advDoc = store.activeAdvancedCurveDocument.flatMap { $0.id == id ? $0 : nil }
        let advBounds = advDoc != nil ? store.activeAdvancedFinalWeightOverrideBounds : nil
        let advPriorCut: Int = {
            guard let profile = advDoc?.advancedProfile, !profile.stages.isEmpty else { return 0 }
            return profile.previousWeightExitBefore(profile.stages.count - 1)
        }()

        self.curveId = id
        self.curveName = localizedName
        self.baseTemperatureC = baseTemp
        self.baseTargetHundredthsGram = baseTarget
        // Built-in `adv-preset-*` templates are strictly read-only even though `isEditable` checks flowRaw.
        self.canWriteBackTemplate = (
            store.activeCustomCurve?.id == id
            && store.activeCustomCurve?.isEditable == true
            && store.activeCustomCurve?.isBuiltInPreset == false
            && !AdvancedCurveProfile.isPresetId(id)
        )
        self.linkedDoseGrams = dose
        self.linkedDoseBeanName = store.currentDefaultDoseBeanName
        self.activeAdvancedDocument = advDoc
        self.advancedFinalWeightBounds = advBounds
        self.advancedPriorWeightCutHundredthsGram = advPriorCut

        let initialTemp = existing?.temperatureC ?? baseTemp
        let initialDisableBBW: Bool
        let initialTargetTenths: Int
        let initialRatio: Double?

        if let advDoc, let advBounds {
            let lowerTenths = max(5, (advBounds.lowerBound + 9) / 10)
            let upperTenths = max(lowerTenths, advBounds.upperBound / 10)
            initialDisableBBW = false
            let activeOverrideCg = store.effectiveAdvancedFinalWeightOverrideHundredthsGram(for: advDoc)
            let seedCg = activeOverrideCg ?? baseTarget
            let clampedTenths = min(max((seedCg + 5) / 10, lowerTenths), upperTenths)
            initialTargetTenths = clampedTenths
            if case .ratio(_, let r) = existing?.yieldMode {
                initialRatio = r
            } else {
                initialRatio = nil
            }
        } else if advDoc != nil {
            initialDisableBBW = false
            initialTargetTenths = 360
            initialRatio = nil
        } else if let mode = existing?.yieldMode {
            switch mode {
            case .disabledManualStop:
                initialDisableBBW = true
                initialTargetTenths = max(50, min(2_000, max(baseTarget / 10, 360)))
                initialRatio = nil
            case .weightGrams(let g):
                initialDisableBBW = false
                initialTargetTenths = max(50, min(2_000, Int((g * 10.0).rounded())))
                initialRatio = nil
            case .ratio(_, let r):
                initialDisableBBW = false
                initialTargetTenths = max(50, min(2_000, (mode.targetHundredthsGram + 5) / 10))
                initialRatio = r
            }
        } else {
            initialDisableBBW = (baseTarget == 0)
            initialTargetTenths = max(50, min(2_000, baseTarget > 0 ? (baseTarget + 5) / 10 : 360))
            initialRatio = nil
        }

        _temperatureC = State(initialValue: min(max(initialTemp, 75), 105))
        _targetTenthsGram = State(initialValue: initialTargetTenths)
        _selectedRatio = State(initialValue: initialRatio)
        _disableBBW = State(initialValue: initialDisableBBW)
        _predictiveEnabled = State(initialValue: existing?.predictiveStopEnabled ?? store.predictiveStopEnabled)
    }

    private var draftOverride: OneShotBrewOverride {
        let tempOverride: Int? = (temperatureC != baseTemperatureC) ? temperatureC : nil
        let yieldOverride: OneShotYieldMode?
        if disableBBW {
            yieldOverride = (baseTargetHundredthsGram == 0) ? nil : .disabledManualStop
        } else if let ratio = selectedRatio {
            yieldOverride = .ratio(doseGrams: linkedDoseGrams, ratio: ratio)
        } else {
            let candidateHundredths = targetTenthsGram * 10
            yieldOverride = (candidateHundredths != baseTargetHundredthsGram)
                ? .weightGrams(Double(targetTenthsGram) / 10.0)
                : nil
        }
        let predictiveOverride: Bool? = (predictiveEnabled != store.predictiveStopEnabled) ? predictiveEnabled : nil
        return OneShotBrewOverride(
            curveId: curveId,
            temperatureC: tempOverride,
            yieldMode: yieldOverride,
            estimatedDoseGrams: linkedDoseGrams,
            predictiveStopEnabled: predictiveOverride
        )
    }

    private var previewResult: OneShotBrewOverrideResult? {
        let candidate = OneShotBrewOverride(
            curveId: curveId,
            temperatureC: temperatureC,
            yieldMode: disableBBW
                ? .disabledManualStop
                : (selectedRatio.map { .ratio(doseGrams: linkedDoseGrams, ratio: $0) }
                    ?? .weightGrams(Double(targetTenthsGram) / 10.0)),
            estimatedDoseGrams: linkedDoseGrams,
            predictiveStopEnabled: predictiveEnabled
        )
        return store.previewOneShotOverride(candidate)
    }

    private var fw114Warning: String? {
        OneShotBrewOverride.preheatCapWarning(
            requestedTemperatureC: temperatureC,
            studioMode: store.latestSettings?.studioMode ?? false,
            firmwareInteger: store.latestSettings?.firmwareInteger
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    scopeDisclaimerBanner.hoyiTypeBoundary()

                    if let fwWarning = fw114Warning {
                        warningBanner(
                            icon: "thermometer.high",
                            text: fwWarning
                        )
                        .hoyiTypeBoundary()
                    }

                    if !isAdvancedCurve, let preview = previewResult, preview.waterLimitRelaxed, let notice = preview.notices.first {
                        infoNoticeBanner(
                            icon: "drop.degreesign.fill",
                            text: notice
                        )
                        .hoyiTypeBoundary()
                    }

                    if let inlineErrorMessage {
                        warningBanner(
                            icon: "exclamationmark.triangle.fill",
                            text: inlineErrorMessage
                        )
                        .hoyiTypeBoundary()
                    }

                    temperatureSection.hoyiTypeBoundary()
                    yieldTargetSection.hoyiTypeBoundary()
                    if !isAdvancedCurve {
                        predictiveStopSection.hoyiTypeBoundary()
                    }
                    actionButtonsSection.hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.homePage)
            .navigationTitle(strings.bi("本次微调", "Quick Tweak"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings("island_pop_close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
            }
        }
        .hoyiTypeBoundary()
        .hoyiHaptic(.selection, trigger: hapticTrigger)
    }

    // MARK: - Top Scope Notice

    private var scopeDisclaimerBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "仅对 App 启动的本次萃取生效，不影响左拨杆手动冲煮",
                    "Applies to this App-started shot only; manual left-lever brews stay unchanged"
                ))
                .hoyiTypography(.auxiliary, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Text(curveName.isEmpty ? strings("home_curve_missing") : curveName)
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                Text(verbatim: "· \(baseTemperatureC)°C")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                if baseTargetHundredthsGram > 0 {
                    let baseGrams = String(
                        format: "%.1f",
                        locale: Locale(identifier: "en_US_POSIX"),
                        Double(baseTargetHundredthsGram) / 100.0
                    )
                    Text(verbatim: "· \(baseGrams) g")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
                if let advDoc = activeAdvancedDocument {
                    let pres = CurveLibraryFilterPolicy.recipePresentation(for: advDoc)
                    let stagesText = pres.stageCount == 1
                        ? HoyiV010Strings.string("curve_stage_single", language: store.language)
                        : HoyiV010Strings.format("curve_stage_count_format", language: store.language, pres.stageCount)
                    Text(verbatim: "· \(stagesText)")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }
            if activeAdvancedDocument?.isBuiltInPreset == true {
                Text(strings.bi(
                    "内置高级预设为只读模板，微调仅对本次萃取生效。",
                    "Built-in advanced presets are read-only; adjustments apply to this shot only."
                ))
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
        .accessibilityIdentifier("oneshot_override_scope_notice")
    }

    // MARK: - Temperature Card

    private var temperatureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("萃取水温", "Brew Temperature"))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)

            HoyiNumericStepperRow(
                title: strings.bi("目标水温", "Temperature"),
                value: $temperatureC,
                range: OneShotBrewOverride.temperatureRange,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "oneshot_temp_stepper"
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: false)
    }

    // MARK: - Yield & Brew Ratio Card

    private var yieldTargetSection: some View {
        let doseText = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), linkedDoseGrams)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(strings.bi("目标液重与粉液比", "Target Yield & Brew Ratio"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer(minLength: 4)
                if let beanName = linkedDoseBeanName, !beanName.isEmpty {
                    Text(verbatim: "\(beanName) · \(doseText) g")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                } else {
                    Text(verbatim: "\(strings.bi("估粉重", "Est. Dose")) \(doseText) g")
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
            }

            if isAdvancedCurve {
                if let bounds = advancedFinalWeightBounds {
                    if advancedPriorWeightCutHundredthsGram > 0 {
                        let prevText = CurveLibraryFilterPolicy.formatGramsCompact(
                            hundredthsGram: advancedPriorWeightCutHundredthsGram
                        )
                        let minText = CurveLibraryFilterPolicy.formatGramsCompact(
                            hundredthsGram: bounds.lowerBound
                        )
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "arrow.up.to.line")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(theme.preheatAmber)
                                .padding(.top, 2)
                            Text(verbatim: strings.bi(
                                "前序阶段含 \(prevText) g 液重切段，末段目标液重下限为 \(minText) g（至少高出 0.5 g）。",
                                "Prior stage cuts at \(prevText) g; final target weight floor is \(minText) g (+0.5 g)."
                            ))
                            .hoyiTypography(.caption, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
                        .accessibilityIdentifier("oneshot_advanced_weight_floor_hint")
                    }

                    ratioQuickCapsules

                    HoyiNumericStepperRow(
                        title: strings.bi("末段目标液重", "Final Target Weight"),
                        value: Binding(
                            get: { targetTenthsGram },
                            set: { newValue in
                                targetTenthsGram = min(
                                    max(newValue, weightStepperRangeTenths.lowerBound),
                                    weightStepperRangeTenths.upperBound
                                )
                                selectedRatio = nil
                            }
                        ),
                        range: weightStepperRangeTenths,
                        step: 5,
                        format: .tenths(unit: "g"),
                        accent: theme.weight,
                        accessibilityId: "oneshot_weight_stepper"
                    )
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "timer")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(theme.muted)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(HoyiV010Strings.string("curve_advanced_end_by_stage", language: store.language))
                                .hoyiTypography(.auxiliary, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                            Text(strings.bi(
                                "当前高级曲线末段按时间或水量结束，不支持按重停机微调；仍可微调本次水温。",
                                "This advanced profile finishes by time or water volume, so final weight override is unavailable. Temperature can still be adjusted."
                            ))
                            .hoyiTypography(.caption, weightOverride: 400)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
                }
            } else {
                Toggle(isOn: $disableBBW) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(strings.bi("本次关闭按重停机", "Disable Stop-by-Weight This Shot"))
                            .hoyiTypography(.auxiliary, weightOverride: 550)
                            .foregroundStyle(theme.ink)
                        Text(strings.bi(
                            "开启后按水量上限或手动停止结束，不依赖电子秤停机。",
                            "Ends by curve water limit or manual stop instead of scale weight."
                        ))
                        .hoyiTypography(.caption, weightOverride: 400)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(theme.switchOn)
                .frame(minHeight: 48)
                .accessibilityIdentifier("oneshot_disable_bbw_toggle")

                if !disableBBW {
                    HoyiHairlineDivider()

                    ratioQuickCapsules

                    HoyiNumericStepperRow(
                        title: strings.bi("目标液重", "Target Weight"),
                        value: Binding(
                            get: { targetTenthsGram },
                            set: { newValue in
                                targetTenthsGram = newValue
                                selectedRatio = nil
                            }
                        ),
                        range: weightStepperRangeTenths,
                        step: 5,
                        format: .tenths(unit: "g"),
                        accent: theme.weight,
                        accessibilityId: "oneshot_weight_stepper"
                    )
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: false)
    }

    /// Non-lazy 2-row ratio capsule strip (zero `LazyVGrid`, safe in 440pt landscape).
    private var ratioQuickCapsules: some View {
        let firstRow = Array(OneShotBrewOverride.presetRatios.prefix(3))
        let secondRow = Array(OneShotBrewOverride.presetRatios.dropFirst(3))
        return VStack(alignment: .leading, spacing: 8) {
            Text(strings.bi("粉液比快捷设定", "Quick Brew Ratio"))
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)

            HStack(spacing: 8) {
                ForEach(firstRow, id: \.self) { ratio in
                    ratioCapsuleButton(ratio: ratio)
                }
            }
            HStack(spacing: 8) {
                ForEach(secondRow, id: \.self) { ratio in
                    ratioCapsuleButton(ratio: ratio)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func ratioCapsuleButton(ratio: Double) -> some View {
        let isSelected = selectedRatio.map { abs($0 - ratio) < 0.001 } ?? false
        let ratioLabel = String(format: "1:%.1f", locale: Locale(identifier: "en_US_POSIX"), ratio)
        let targetGrams = linkedDoseGrams * ratio
        let targetLabel = String(format: "%.1fg", locale: Locale(identifier: "en_US_POSIX"), targetGrams)
        let idSuffix = String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), ratio)
            .replacingOccurrences(of: ".", with: "_")
        let ratioHundredths = OneShotYieldMode.ratio(doseGrams: linkedDoseGrams, ratio: ratio).targetHundredthsGram
        let ratioTenths = (ratioHundredths + 5) / 10
        let isOutOfAdvancedFloor = isAdvancedCurve && ratioTenths < weightStepperRangeTenths.lowerBound

        return Button {
            hapticTrigger &+= 1
            let clamped = min(max(ratioTenths, weightStepperRangeTenths.lowerBound), weightStepperRangeTenths.upperBound)
            targetTenthsGram = clamped
            selectedRatio = (clamped == ratioTenths) ? ratio : nil
        } label: {
            VStack(spacing: 1) {
                Text(verbatim: ratioLabel)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .monospacedDigit()
                Text(verbatim: targetLabel)
                    .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                    .monospacedDigit()
                    .opacity(0.85)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity)
            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(isSelected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
        .disabled(isOutOfAdvancedFloor)
        .accessibilityIdentifier("oneshot_ratio_\(idSuffix)")
    }

    // MARK: - Predictive Stop & Learned Lag Card

    private var predictiveStopSection: some View {
        let lagEntry = store.learnedLagEntry(for: curveId)
        let effectiveLagMs = store.effectiveStopLagMs(for: curveId)
        return VStack(alignment: .leading, spacing: 10) {
            Text(strings.bi("预测停泵", "Predictive Stop"))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)

            Toggle(isOn: $predictiveEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("按实时流速提前停泵", "Stop Early by Live Flow"))
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                    Text(strings.bi(
                        "按当前出液流速自动提前停泵，减少余滴过冲。",
                        "Stops slightly early from live flow rate to reduce drip overshoot."
                    ))
                    .hoyiTypography(.caption, weightOverride: 400)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(theme.switchOn)
            .frame(minHeight: 48)
            .accessibilityIdentifier("oneshot_predictive_stop_toggle")

            HoyiHairlineDivider()

            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(strings.bi("余滴提前量", "Stop Lead Time"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    HStack(spacing: 6) {
                        Text(verbatim: "\(effectiveLagMs) ms")
                            .hoyiNumericReadout(.action, weightOverride: 700, rounded: true)
                            .foregroundStyle(theme.ink)
                        if let lagEntry, lagEntry.sampleCount > 0 {
                            let overshootText = String(
                                format: "%+.1f g",
                                locale: Locale(identifier: "en_US_POSIX"),
                                Double(lagEntry.lastOvershootHundredthsGram) / 100.0
                            )
                            Text(verbatim: "· \(lagEntry.sampleCount)\(strings.bi("杯校准", " shots")) · \(strings.bi("上次偏差", "last")) \(overshootText)")
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else {
                            Text(strings.bi("· 默认值（出杯后自动校准）", "· Default (calibrates after shots)"))
                                .hoyiTypography(.caption, weightOverride: 400)
                                .foregroundStyle(theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let lagEntry, lagEntry.sampleCount > 0 {
                    Button {
                        hapticTrigger &+= 1
                        Task { await store.resetLearnedLag(for: curveId) }
                    } label: {
                        Text(strings.bi("重置", "Reset"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .padding(.horizontal, 12)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))
                    .accessibilityIdentifier("oneshot_reset_learned_lag_button")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: false)
    }

    // MARK: - Bottom Action Buttons

    private var actionButtonsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                hapticTrigger &+= 1
                Task {
                    if let advDoc = activeAdvancedDocument {
                        let tempOverride: Int? = (temperatureC != baseTemperatureC) ? temperatureC : nil
                        let baseOverride = OneShotBrewOverride(
                            curveId: curveId,
                            temperatureC: tempOverride,
                            yieldMode: nil,
                            estimatedDoseGrams: linkedDoseGrams,
                            predictiveStopEnabled: nil
                        )
                        store.applyOneShotOverride(baseOverride.isEmpty ? nil : baseOverride)
                        if advancedFinalWeightBounds != nil {
                            let candidateCg = targetTenthsGram * 10
                            let overrideCg: Int? = (candidateCg != baseTargetHundredthsGram) ? candidateCg : nil
                            store.setAdvancedFinalTargetWeightOverride(overrideCg, for: advDoc)
                        }
                        dismiss()
                    } else {
                        await store.setPredictiveStopEnabled(predictiveEnabled)
                        let next = draftOverride
                        store.applyOneShotOverride(next.isEmpty ? nil : next)
                        dismiss()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 14, weight: .bold))
                    Text(strings.bi("仅本次生效", "Apply for This Shot Only"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
            .disabled(isWritingTemplate)
            .accessibilityIdentifier("oneshot_override_apply_once_button")

            if canWriteBackTemplate {
                Button {
                    hapticTrigger &+= 1
                    isWritingTemplate = true
                    inlineErrorMessage = nil
                    Task {
                        if !isAdvancedCurve {
                            await store.setPredictiveStopEnabled(predictiveEnabled)
                        }
                        let yieldForWriteback: OneShotYieldMode? = {
                            if isAdvancedCurve {
                                return advancedFinalWeightBounds != nil
                                    ? .weightGrams(Double(targetTenthsGram) / 10.0)
                                    : nil
                            }
                            if disableBBW { return .disabledManualStop }
                            return selectedRatio.map { .ratio(doseGrams: linkedDoseGrams, ratio: $0) }
                                ?? .weightGrams(Double(targetTenthsGram) / 10.0)
                        }()
                        let candidate = OneShotBrewOverride(
                            curveId: curveId,
                            temperatureC: temperatureC,
                            yieldMode: yieldForWriteback,
                            estimatedDoseGrams: linkedDoseGrams,
                            predictiveStopEnabled: isAdvancedCurve ? nil : predictiveEnabled
                        )
                        let err = await store.writeBackOneShotOverrideToCustomTemplate(candidate)
                        isWritingTemplate = false
                        if let err {
                            inlineErrorMessage = err
                        } else {
                            dismiss()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 14, weight: .semibold))
                        Text(strings.bi("同步写回模板", "Write Back to Template"))
                            .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWritingTemplate)
                .accessibilityIdentifier("oneshot_override_writeback_button")
            }

            if store.activeOneShotOverrideForCurrentCurve != nil {
                Button {
                    hapticTrigger &+= 1
                    store.clearOneShotOverride()
                    dismiss()
                } label: {
                    Text(strings.bi("清除本次微调", "Clear One-Shot Override"))
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWritingTemplate)
                .accessibilityIdentifier("oneshot_override_clear_button")
            }
        }
    }

    // MARK: - Banners

    private func warningBanner(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 1)
            Text(text)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
    }

    private func infoNoticeBanner(icon: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.water)
                .padding(.top, 1)
            Text(text)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: false)
    }
}
