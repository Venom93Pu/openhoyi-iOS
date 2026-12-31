import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Semantic Curve Wizard form section embedded inside `CustomCurveEditorView`.
///
/// Design invariants:
/// - Non-lazy `VStack` + `HStack` layout (zero `LazyVGrid`) for iPhone 440pt landscape safety.
/// - Every numeric parameter uses `HoyiNumericStepperRow` (`>= 48x48pt` targets + direct keyboard entry).
/// - All numbers render with `Text(verbatim:)`; complex cards carry `.hoyiTypeBoundary()`.
/// - Editing any control emits `onSemanticEdit(nextParameters)` so viewing an approximate curve
///   never overwrites existing exact 4-stage values until the user explicitly makes a change.
struct CurveSemanticEditorSection: View {
    let parameters: CurveSemanticParameters
    let isApproximate: Bool
    let hasUserEditedSemantic: Bool
    let highlightedSection: CurveSemanticSection?
    let defaultDoseGrams: Double
    let defaultBeanName: String?
    let photoWallpaper: Bool
    let onSelectStyle: (CurveSemanticStyle) -> Void
    let onSemanticEdit: (CurveSemanticParameters) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private static let quickRatioTenths: [Int] = [15, 20, 25, 30]

    private var isFlowStyle: Bool {
        parameters.style.usesFlowControl
    }

    private var targetUnit: String {
        isFlowStyle ? "ml/s" : "bar"
    }

    private var targetAccent: Color {
        isFlowStyle ? theme.flow : theme.pressure
    }

    private var isRatioLinked: Bool {
        parameters.doseTenthsG != nil && parameters.brewRatioTenths != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isApproximate && !hasUserEditedSemantic {
                approximateNoticeCard
                    .hoyiTypeBoundary()
            }

            styleSelectorCard
                .hoyiTypeBoundary()

            preinfusionCard
                .id(Self.scrollAnchor(for: .preinfusion))
                .hoyiTypeBoundary()

            mainExtractionCard
                .id(Self.scrollAnchor(for: .mainExtraction))
                .hoyiTypeBoundary()

            tailDeclineCard
                .id(Self.scrollAnchor(for: .tailDecline))
                .hoyiTypeBoundary()

            temperatureAndYieldCard
                .id(Self.scrollAnchor(for: .temperatureAndYield))
                .hoyiTypeBoundary()
        }
        .hoyiTypeBoundary()
    }

    static func scrollAnchor(for section: CurveSemanticSection) -> String {
        "curve_semantic_section_\(section.rawValue)"
    }

    // MARK: - Honest Approximation Notice

    private var approximateNoticeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
                .padding(.top, 1)
            Text(strings.bi(
                "当前曲线含自定义分段或进阶设置，切换至此视图不会改动原参数；调整下方任意项后将按语义方案重新生成分段。",
                "This curve has custom stage values or advanced options. Viewing here keeps them intact until you adjust a control below."
            ))
            .hoyiTypography(.caption)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityIdentifier("custom_curve_semantic_approx_notice")
    }

    // MARK: - 4 Built-In Brew Styles (Non-Lazy 2x2 Stack)

    private var styleSelectorCard: some View {
        HoyiGroupedSection(
            title: strings.bi("萃取风格", "Brew Style"),
            footer: strings.bi(
                "选择风格起点后可继续微调下方预浸、主萃与尾段参数。",
                "Pick a starting style, then fine-tune preinfusion, main extraction, and finish below."
            ),
            photoWallpaper: photoWallpaper
        ) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    styleCardButton(.classicNineBar)
                    styleCardButton(.leverDecline)
                }
                HStack(spacing: 8) {
                    styleCardButton(.lightRoastBloomFlow)
                    styleCardButton(.gentleLowPressure)
                }
            }
        }
    }

    private func styleCardButton(_ style: CurveSemanticStyle) -> some View {
        let selected = parameters.style == style
        let tint = style.usesFlowControl ? theme.flow : theme.pressure
        let title = styleTitle(style)
        let subtitle = styleSubtitle(style)

        return Button {
            onSelectStyle(style)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                    Text(title)
                        .hoyiTypography(.auxiliary, weightOverride: selected ? 700 : 550, singleLine: true)
                        .foregroundStyle(selected ? tint : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(tint)
                    }
                }
                Text(subtitle)
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(selected ? tint.opacity(theme.isDark ? 0.18 : 0.10) : theme.innerCellFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(
                        selected ? tint : theme.cardBorderStroke,
                        lineWidth: selected ? 1.5 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("custom_curve_semantic_style_\(style.rawValue)")
    }

    // MARK: - Section 1: Preinfusion

    private var preinfusionCard: some View {
        let isHighlighted = highlightedSection == .preinfusion
        let intensityTitle = isFlowStyle
            ? strings.bi("预浸流速", "Preinfusion Flow")
            : strings.bi("预浸压力", "Preinfusion Pressure")

        return HoyiGroupedSection(
            title: strings.bi("预浸泡", "Preinfusion"),
            photoWallpaper: photoWallpaper
        ) {
            HoyiNumericStepperRow(
                title: strings.bi("预浸时长", "Preinfusion Time"),
                value: binding(\.preinfusionSeconds),
                range: CurveSemanticParameters.preinfusionSecondsRange,
                step: 1,
                format: .integer(unit: "s"),
                accent: theme.flow,
                accessibilityId: "custom_curve_semantic_preinfusion_sec"
            )

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: intensityTitle,
                value: binding(\.preinfusionIntensityTenths),
                range: parameters.style.preinfusionIntensityRangeTenths,
                step: 5,
                format: .tenths(unit: targetUnit),
                accent: targetAccent,
                accessibilityId: "custom_curve_semantic_preinfusion_intensity"
            )
        }
        .overlay(highlightBorder(active: isHighlighted, color: targetAccent))
    }

    // MARK: - Section 2: Main Extraction

    private var mainExtractionCard: some View {
        let isHighlighted = highlightedSection == .mainExtraction
        let peakTitle = isFlowStyle
            ? strings.bi("主萃峰值流速", "Main Peak Flow")
            : strings.bi("主萃峰值压力", "Main Peak Pressure")

        return HoyiGroupedSection(
            title: strings.bi("主萃取", "Main Extraction"),
            photoWallpaper: photoWallpaper
        ) {
            HoyiNumericStepperRow(
                title: peakTitle,
                value: binding(\.mainPeakTargetTenths),
                range: parameters.style.mainPeakTargetRangeTenths,
                step: 5,
                format: .tenths(unit: targetUnit),
                accent: targetAccent,
                accessibilityId: "custom_curve_semantic_peak_target"
            )
        }
        .overlay(highlightBorder(active: isHighlighted, color: targetAccent))
    }

    // MARK: - Section 3: Tail Decline

    private var tailDeclineCard: some View {
        let isHighlighted = highlightedSection == .tailDecline
        let tailTenths = parameters.computedTailTargetTenths
        let tailFormatted = String(
            format: "%.1f",
            locale: Locale(identifier: "en_US_POSIX"),
            Double(tailTenths) / 10.0
        )
        let tailHint = strings.bi(
            "尾段目标约 \(tailFormatted) \(targetUnit)",
            "Tail target ~\(tailFormatted) \(targetUnit)"
        )

        return HoyiGroupedSection(
            title: strings.bi("尾段衰减", "Tail Decline"),
            footer: tailHint,
            photoWallpaper: photoWallpaper
        ) {
            HoyiNumericStepperRow(
                title: strings.bi("尾段下降幅度", "Decline Amount"),
                value: binding(\.tailDeclinePercent),
                range: CurveSemanticParameters.tailDeclinePercentRange,
                step: 5,
                format: .integer(unit: "%"),
                accent: targetAccent,
                accessibilityId: "custom_curve_semantic_tail_decline"
            )
        }
        .overlay(highlightBorder(active: isHighlighted, color: targetAccent))
    }

    // MARK: - Section 4: Temperature, Target Yield & Brew Ratio

    private var temperatureAndYieldCard: some View {
        let ratioToggleBinding = Binding<Bool>(
            get: { isRatioLinked },
            set: { enabled in
                if enabled {
                    let seedDose = min(max(Int((defaultDoseGrams * 10.0).rounded()), 50), 400)
                    let inferredRatio: Int = {
                        guard parameters.targetWeightTenthsG > 0, seedDose > 0 else { return 20 }
                        let raw = Int((Double(parameters.targetWeightTenthsG) * 10.0 / Double(seedDose)).rounded())
                        return min(max(raw, 10), 60)
                    }()
                    onSemanticEdit(parameters.applyingBrewRatio(doseTenthsG: seedDose, ratioTenths: inferredRatio))
                } else {
                    var next = parameters
                    next.doseTenthsG = nil
                    next.brewRatioTenths = nil
                    onSemanticEdit(next)
                }
            }
        )

        return HoyiGroupedSection(
            title: strings.bi("水温、液重与水量", "Temp, Yield & Water"),
            photoWallpaper: photoWallpaper
        ) {
            HoyiNumericStepperRow(
                title: strings.bi("冲煮水温", "Brew Temperature"),
                value: binding(\.temperatureC),
                range: CurveSemanticParameters.temperatureRange,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "custom_curve_semantic_temperature"
            )

            HoyiHairlineDivider()

            Toggle(isOn: ratioToggleBinding) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("按粉液比联动目标液重", "Calculate Yield by Brew Ratio"))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                    if let defaultBeanName, !defaultBeanName.isEmpty {
                        Text(strings.bi("参考默认豆：\(defaultBeanName)", "Default bean: \(defaultBeanName)"))
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            }
            .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            .tint(theme.switchOn)
            .accessibilityIdentifier("custom_curve_semantic_ratio_toggle")

            if isRatioLinked,
               let doseTenths = parameters.doseTenthsG,
               let ratioTenths = parameters.brewRatioTenths {
                let doseBinding = Binding<Int>(
                    get: { doseTenths },
                    set: { newDose in
                        onSemanticEdit(parameters.applyingBrewRatio(doseTenthsG: newDose, ratioTenths: ratioTenths))
                    }
                )
                let ratioBinding = Binding<Int>(
                    get: { ratioTenths },
                    set: { newRatio in
                        onSemanticEdit(parameters.applyingBrewRatio(doseTenthsG: doseTenths, ratioTenths: newRatio))
                    }
                )

                HoyiHairlineDivider()

                HStack(spacing: 8) {
                    ForEach(Self.quickRatioTenths, id: \.self) { preset in
                        let selected = ratioTenths == preset
                        let ratioLabel = String(
                            format: "1:%.1f",
                            locale: Locale(identifier: "en_US_POSIX"),
                            Double(preset) / 10.0
                        )
                        Button {
                            onSemanticEdit(parameters.applyingBrewRatio(doseTenthsG: doseTenths, ratioTenths: preset))
                        } label: {
                            Text(verbatim: ratioLabel)
                                .hoyiNumericReadout(.caption, weightOverride: selected ? 700 : 550, rounded: false)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                    }
                }

                HoyiNumericStepperRow(
                    title: strings.bi("参考粉重", "Dose"),
                    value: doseBinding,
                    range: CurveSemanticParameters.doseTenthsRange,
                    step: 5,
                    format: .tenths(unit: "g"),
                    accent: theme.coffee,
                    accessibilityId: "custom_curve_semantic_dose"
                )

                HoyiNumericStepperRow(
                    title: strings.bi("粉液比 (1:N)", "Brew Ratio (1:N)"),
                    value: ratioBinding,
                    range: CurveSemanticParameters.brewRatioTenthsRange,
                    step: 1,
                    format: .tenths(unit: "×"),
                    accent: theme.weight,
                    accessibilityId: "custom_curve_semantic_ratio"
                )
            }

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: strings.bi("目标液重（0 为按水量停）", "Target Yield (0 = Water Stop)"),
                value: Binding<Int>(
                    get: { parameters.targetWeightTenthsG },
                    set: { newWeight in
                        var next = parameters
                        next.targetWeightTenthsG = newWeight
                        next.doseTenthsG = nil
                        next.brewRatioTenths = nil
                        onSemanticEdit(next)
                    }
                ),
                range: CurveSemanticParameters.targetWeightTenthsRange,
                step: 5,
                format: .tenths(unit: "g"),
                accent: theme.weight,
                accessibilityId: "custom_curve_semantic_target_weight"
            )

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: strings.bi("总水量上限", "Total Water Limit"),
                value: binding(\.totalWaterLimitMl),
                range: CurveSemanticParameters.totalWaterLimitRange,
                step: 5,
                format: .integer(unit: "ml"),
                accent: theme.water,
                accessibilityId: "custom_curve_semantic_total_water"
            )
        }
    }

    // MARK: - Helpers

    private func binding<T>(_ keyPath: WritableKeyPath<CurveSemanticParameters, T>) -> Binding<T> {
        Binding(
            get: { parameters[keyPath: keyPath] },
            set: { newValue in
                var next = parameters
                next[keyPath: keyPath] = newValue
                onSemanticEdit(next)
            }
        )
    }

    @ViewBuilder
    private func highlightBorder(active: Bool, color: Color) -> some View {
        if active {
            RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                .strokeBorder(color, lineWidth: 1.8)
                .allowsHitTesting(false)
        }
    }

    private func styleTitle(_ style: CurveSemanticStyle) -> String {
        switch style {
        case .classicNineBar:
            return strings.bi("经典 9 bar", "Classic 9 bar")
        case .leverDecline:
            return strings.bi("模拟拉杆渐降", "Lever Decline")
        case .lightRoastBloomFlow:
            return strings.bi("浅烘长焖高流", "Light Roast Flow")
        case .gentleLowPressure:
            return strings.bi("低压柔和", "Gentle Low Bar")
        }
    }

    private func styleSubtitle(_ style: CurveSemanticStyle) -> String {
        switch style {
        case .classicNineBar:
            return strings.bi("均衡醇厚 · 3 段压力", "Balanced · 3-stage bar")
        case .leverDecline:
            return strings.bi("绵密甜感 · 4 段渐降", "Syrupy · 4-stage decline")
        case .lightRoastBloomFlow:
            return strings.bi("花果清晰 · 3 段变流", "Clarity · 3-stage flow")
        case .gentleLowPressure:
            return strings.bi("柔和容错 · 6 bar 压力", "Soft · 6 bar pressure")
        }
    }
}
