import HoyiData
import HoyiPresentation
import SwiftUI

// MARK: - Studio Monochrome Toggle Style (Zero Green, High Contrast in Light & Dark)

/// Studio-mode monochrome toggle style preserving native `Toggle` semantics (`.switch` in XCUITest)
/// while avoiding green accents or white-on-white thumb collisions in OLED dark mode.
struct StudioMonochromeToggleStyle: ToggleStyle {
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let isOn = configuration.isOn
        let trackFill: Color = {
            if !isEnabled {
                return theme.disabled
            }
            if theme.isStudio {
                return isOn
                    ? theme.primary
                    : (theme.isDark ? Color(.sRGB, red: 0.22, green: 0.22, blue: 0.25, opacity: 1) : Color(.sRGB, red: 0.84, green: 0.84, blue: 0.86, opacity: 1))
            }
            return isOn ? theme.switchOn : theme.switchOff
        }()
        let thumbFill: Color = {
            if !isEnabled {
                return theme.onDisabled.opacity(0.6)
            }
            if theme.isStudio {
                return isOn ? theme.onPrimary : (theme.isDark ? Color(.sRGB, red: 0.86, green: 0.86, blue: 0.90, opacity: 1) : .white)
            }
            return .white
        }()

        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(trackFill)
                    .frame(width: 50, height: 30)
                Circle()
                    .fill(thumbFill)
                    .frame(width: 24, height: 24)
                    .shadow(color: Color.black.opacity(theme.isDark ? 0.25 : 0.14), radius: 2, x: 0, y: 1)
                    .padding(3)
            }
            .hoyiTouchTarget(minWidth: 50, minHeight: 48)
            .animation(HoyiMotion.microPress, value: isOn)
        }
        .buttonStyle(.hoyiChrome(scaleOnPress: false))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) {
                configuration.label
            }
        }
    }
}

// MARK: - Bean Detail Bento Header (Edit-Only Trailing Button, Zero Print Placeholder)

struct BeanDetailBentoHeader: View {
    let displayName: String
    let subtitle: String?
    let phase: BeanPhaseInfo
    let isDefaultBean: Bool
    let isLessThanOneCup: Bool
    let isArchived: Bool
    let compact: Bool
    let onEdit: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var warmGold: Color { theme.tokens.warmGold.color }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                Text(displayName)
                    .hoyiTypography(compact ? .section : .title, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                BeanDetailBadgeStrip(
                    phase: phase,
                    isDefaultBean: isDefaultBean,
                    isLessThanOneCup: isLessThanOneCup,
                    isArchived: isArchived,
                    warmGold: warmGold
                )

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Single pencil Edit button: 32×32pt visual face inside >=48×48pt hit target, 0pt trailing flush.
            // Zero print button / zero printer placeholder.
            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .frame(width: 32, height: 32)
                    .background(
                        Circle()
                            .fill(theme.innerCellFill)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                    )
                    .frame(width: 48, height: 48, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.hoyiChrome)
            .accessibilityLabel(strings("bean_v3_edit_profile"))
            .accessibilityIdentifier("beans_detail_edit_button")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct BeanDetailBadgeStrip: View {
    let phase: BeanPhaseInfo
    let isDefaultBean: Bool
    let isLessThanOneCup: Bool
    let isArchived: Bool
    let warmGold: Color

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                BeanPhaseBadgePill(phase: phase)

                if isDefaultBean {
                    Text(strings("default_bean_toggle_label"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.onPrimary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.primary))
                        .accessibilityIdentifier("beans_detail_default_badge")
                }

                if isLessThanOneCup {
                    Text(strings.bi("不足 1 杯", "<1 cup"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(warmGold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(warmGold.opacity(theme.isDark ? 0.22 : 0.14)))
                }

                if isArchived {
                    Text(strings("beans_archived_badge"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                }
            }
        }
    }
}

struct BeanPhaseBadgePill: View {
    let phase: BeanPhaseInfo

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let resolved = resolveLabelAndTint()
        Text(resolved.label)
            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
            .foregroundStyle(resolved.tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule(style: .continuous).fill(resolved.tint.opacity(theme.isDark ? 0.22 : 0.12)))
    }

    private func resolveLabelAndTint() -> (label: String, tint: Color) {
        if phase.isFreezePaused {
            if let days = phase.daysSinceRoast {
                return (
                    strings.bi("已冷冻 · 暂停于第 \(days) 天", "Frozen · Paused at Day \(days)"),
                    theme.water
                )
            }
            return (strings("bean_v3_phase_frozen"), theme.water)
        }
        switch phase.phase {
        case .resting:
            if let rem = phase.daysRemainingInPhase {
                return (strings.bi("养豆中 · D-\(rem)", "Resting · D-\(rem)"), theme.preheatAmber)
            }
            if let days = phase.daysSinceRoast {
                return (strings.format("bean_v3_phase_resting_short", days), theme.preheatAmber)
            }
            return (strings.bi("养豆期", "Resting"), theme.preheatAmber)
        case .peak:
            if let rem = phase.daysRemainingInPhase {
                return ("\(strings("bean_v3_phase_peak_short")) · \(rem)d", theme.success)
            }
            return (strings("bean_v3_phase_peak_short"), theme.success)
        case .decline:
            if let past = phase.daysPastPeak {
                return ("\(strings("bean_v3_phase_decline_short")) · +\(past)d", theme.muted)
            }
            return (strings("bean_v3_phase_decline_short"), theme.muted)
        case .frozen:
            return (strings("bean_v3_phase_frozen"), theme.water)
        case .chilled:
            return (strings("bean_v3_phase_chilled"), theme.water)
        case .transit:
            return (strings("bean_v3_status_transit"), theme.preheatAmber)
        case .done:
            return (strings("bean_v3_phase_done"), theme.muted)
        case .unknown:
            if let days = phase.daysSinceRoast {
                return (days == 0 ? strings("bean_detail_roast_day_today") : strings.format("bean_detail_roast_day_n", days), theme.muted)
            }
            return (strings.bi("在库", "In Stock"), theme.muted)
        }
    }
}

// MARK: - Card 1: Dual Synchronized 5×7 Dot-Matrix KPI + 6pt Stock Progress Bar

struct BeanCupMatrixCard: View {
    let balance: BatchBalance
    let estimate: BeanCupEstimate.Estimate?
    let perCupCostText: String?
    let compact: Bool
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var warmGold: Color { theme.tokens.warmGold.color }
    private var isLessThanOneCup: Bool { estimate?.isLessThanOneCup == true }

    private var effectiveTotalMg: Int64 {
        estimate?.effectiveTotalMg ?? max(balance.batch.initialMg, max(0, balance.balanceMg))
    }

    private var remainingRatio: Double {
        if let estimate { return min(1.0, max(0.0, estimate.remainingRatio)) }
        guard effectiveTotalMg > 0 else { return 0 }
        return min(1.0, max(0.0, Double(max(0, balance.balanceMg)) / Double(effectiveTotalMg)))
    }

    var body: some View {
        let dotStep: CGFloat = compact ? 3.4 : 4.0
        let dotRadius: CGFloat = compact ? 1.45 : 1.7
        let matrixHeight: CGFloat = dotStep * 7.0
        let remainingGramsText = BeanQuantity.formatGrams(max(0, balance.balanceMg))
        let totalGramsText = BeanQuantity.formatGrams(effectiveTotalMg)
        let consumedGramsText = BeanQuantity.formatGrams(estimate?.consumedMg ?? max(0, effectiveTotalMg - max(0, balance.balanceMg)))
        let percentText = "\(Int((remainingRatio * 100.0).rounded()))%"
        let kpiInk: Color = isLessThanOneCup ? warmGold : theme.ink

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                // Left KPI: Remaining stock (grams)
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings("bean_detail_remaining_stock"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(theme.muted)

                    HStack(alignment: .bottom, spacing: 4) {
                        StudioDotMatrixView(
                            text: remainingGramsText,
                            dotStep: dotStep,
                            dotRadius: dotRadius,
                            onColor: kpiInk,
                            fallbackRole: .metricHero,
                            fallbackWeight: 700,
                            fallbackColor: kpiInk,
                            horizontalAlignment: .leading,
                            accessibilityLabelText: "\(remainingGramsText) g"
                        )
                        .frame(height: matrixHeight, alignment: .bottomLeading)

                        Text("g")
                            .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                            .foregroundStyle(kpiInk)

                        Text(strings.format("bean_detail_total_grams_suffix", totalGramsText))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .frame(minHeight: matrixHeight, alignment: .bottomLeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Right KPI: Estimated remaining cups
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings("bean_detail_estimated_cups"))
                        .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                        .foregroundStyle(isLessThanOneCup ? warmGold : theme.muted)

                    HStack(alignment: .bottom, spacing: 4) {
                        if let estimate {
                            let cupDisplay = estimate.remainingCupsDisplay
                            let cupUnit = strings(estimate.useSingularUnit ? "bean_detail_cup_unit_singular" : "bean_detail_cup_unit")
                            let totalSuffix = strings.format(
                                compact ? "bean_detail_total_cups_suffix_compact" : "bean_detail_total_cups_suffix",
                                estimate.totalCups
                            )
                            let cupA11y = estimate.isLessThanOneCup
                                ? strings("bean_detail_less_than_one_cup_cd")
                                : strings.format("bean_detail_cups_cd", estimate.remainingCups, estimate.totalCups)

                            StudioDotMatrixView(
                                text: cupDisplay,
                                dotStep: dotStep,
                                dotRadius: dotRadius,
                                onColor: kpiInk,
                                fallbackRole: .metricHero,
                                fallbackWeight: 700,
                                fallbackColor: kpiInk,
                                horizontalAlignment: .leading,
                                accessibilityLabelText: cupA11y
                            )
                            .frame(height: matrixHeight, alignment: .bottomLeading)
                            .accessibilityIdentifier("beans_bento_cups_value")

                            Text(cupUnit)
                                .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                                .foregroundStyle(kpiInk)

                            Text(totalSuffix)
                                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        } else {
                            StudioDotMatrixView(
                                text: "—",
                                dotStep: dotStep,
                                dotRadius: dotRadius,
                                onColor: theme.muted,
                                fallbackRole: .metricHero,
                                fallbackWeight: 700,
                                fallbackColor: theme.muted,
                                horizontalAlignment: .leading
                            )
                            .frame(height: matrixHeight, alignment: .bottomLeading)
                        }
                    }
                    .frame(minHeight: matrixHeight, alignment: .bottomLeading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // 6pt stock progress bar
            GeometryReader { barGeo in
                let ratio = CGFloat(remainingRatio)
                let fillWidth = ratio > 0 ? max(6, barGeo.size.width * ratio) : 0
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.isDark ? Color.white.opacity(0.10) : theme.innerCellFill)
                    if fillWidth > 0 {
                        Capsule(style: .continuous)
                            .fill(isLessThanOneCup ? warmGold : (theme.isStudio ? theme.ink : theme.primary))
                            .frame(width: min(barGeo.size.width, fillWidth))
                    }
                }
            }
            .frame(height: 6)

            // Footer metadata row
            HStack(spacing: 8) {
                if isLessThanOneCup {
                    Text(strings.bi(
                        "余量 \(percentText) · 尾袋清仓保护",
                        "\(percentText) left · Last-bag protection"
                    ))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(warmGold)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                } else {
                    Text(strings.format("bean_detail_stock_footer_left", percentText, consumedGramsText))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 6)

                if let estimate {
                    let basis = strings.format("bean_detail_stock_footer_basis", BeanQuantity.formatGrams(estimate.doseMg))
                    let trailing = perCupCostText.map { "\(basis) · \($0)" } ?? basis
                    Text(trailing)
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("beans_bento_cup_matrix_card")
    }
}

// MARK: - Card 2: Merged Freshness Progress Bar + 3-Column Aligned Dates Grid

struct BeanFreshnessCard: View {
    let batch: BeanBatch
    let beanMeta: BeanMetadata
    let batchMeta: BatchMetadata
    let phase: BeanPhaseInfo
    let compact: Bool
    let photoWallpaper: Bool
    var grindEvaluation: BeanGrindRecommendation.EvaluationResult? = nil
    var defaultCurveName: String? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var effectiveRoastedDay: Int64? {
        BeanMetadataStore.effectiveRoastedOn(batch: batch, batchMeta: batchMeta)
    }

    private var effectiveOpenedDay: Int64? {
        BeanMetadataStore.effectiveOpenedOn(batch: batch, batchMeta: batchMeta)
    }

    private var freshnessSummaryText: String {
        if phase.isFreezePaused {
            if let days = phase.daysSinceRoast {
                return strings.bi("已冷冻 · 暂停于第 \(days) 天", "Frozen · Paused at Day \(days)")
            }
            return strings("bean_v3_phase_frozen")
        }
        guard let days = phase.daysSinceRoast else {
            return strings.bi("未设置烘焙日期", "No roast date")
        }
        let dayPart = days == 0
            ? strings("bean_detail_roast_day_today")
            : strings.format("bean_detail_roast_day_n", days)
        if let rem = phase.daysRemainingInPhase {
            switch phase.phase {
            case .resting:
                return "\(dayPart) · \(strings.bi("还差 \(rem) 天", "\(rem)d to peak"))"
            case .peak:
                return "\(dayPart) · \(strings.bi("赏味窗剩 \(rem) 天", "\(rem)d left"))"
            default:
                return dayPart
            }
        }
        if let past = phase.daysPastPeak {
            return "\(dayPart) · \(strings.bi("超出 \(past) 天", "+\(past)d"))"
        }
        return dayPart
    }

    private var timelineProgress: Double {
        guard let days = phase.daysSinceRoast else { return 0 }
        let rest = max(0, phase.restDays ?? 7)
        let peak = max(rest + 1, phase.peakDays ?? 30)
        let span = Double(max(peak + max(10, peak / 3), 45))
        return min(1.0, max(0.0, Double(days) / span))
    }

    private var restMarkerFraction: Double {
        let rest = max(0, phase.restDays ?? 7)
        let peak = max(rest + 1, phase.peakDays ?? 30)
        let span = Double(max(peak + max(10, peak / 3), 45))
        return min(0.85, max(0.08, Double(rest) / span))
    }

    private var peakMarkerFraction: Double {
        let rest = max(0, phase.restDays ?? 7)
        let peak = max(rest + 1, phase.peakDays ?? 30)
        let span = Double(max(peak + max(10, peak / 3), 45))
        return min(0.92, max(restMarkerFraction + 0.12, Double(peak) / span))
    }

    private var compactSpecs: [(String, String)] {
        var rows: [(String, String)] = []
        let origin = [beanMeta.country, beanMeta.region, beanMeta.farm, beanMeta.altitude]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        if !origin.isEmpty {
            rows.append((strings("bean_v3_card_origin"), origin))
        }
        let processVariety = [beanMeta.process, beanMeta.variety]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
        if !processVariety.isEmpty {
            rows.append((strings("bean_v3_process"), processVariety))
        }
        let roast = [beanMeta.roastLevel, beanMeta.agtron.map { "#\($0)" }]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if !roast.isEmpty {
            rows.append((strings("bean_v3_roast_level"), roast))
        }
        if let defaultCurveName, !defaultCurveName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rows.append((strings.bi("默认曲线", "Default Curve"), defaultCurveName))
        }
        if grindEvaluation == nil && !beanMeta.lastGrind.isEmpty {
            rows.append((
                HoyiV010Strings.string("bean_initial_reference_grind_label", language: strings.language),
                beanMeta.lastGrind
            ))
        }
        return rows
    }

    var body: some View {
        let restDaysLabel = phase.restDays.map { strings.format("bean_v3_timeline_rest_end", $0) }
            ?? strings.format("bean_v3_timeline_rest_end", 7)
        let peakDaysLabel = phase.peakDays.map { strings.format("bean_v3_timeline_peak_end", $0) }
            ?? strings.format("bean_v3_timeline_peak_end", 30)

        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(strings.bi("养豆与赏味进度", "Resting & Peak Progress"))
                    .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 6)
                Text(freshnessSummaryText)
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            if phase.daysSinceRoast != nil {
                VStack(spacing: 6) {
                    GeometryReader { geo in
                        let width = max(1, geo.size.width)
                        let restEndX = width * CGFloat(restMarkerFraction)
                        let peakEndX = width * CGFloat(peakMarkerFraction)
                        let dotX = min(max(5, width * CGFloat(timelineProgress)), width - 5)

                        ZStack(alignment: .leading) {
                            // Full track (decline tail)
                            Capsule(style: .continuous)
                                .fill(theme.isDark ? Color.white.opacity(0.10) : theme.innerCellFill)
                                .frame(height: 6)

                            // Resting segment (warm amber tint)
                            Capsule(style: .continuous)
                                .fill(theme.preheatAmber.opacity(theme.isDark ? 0.45 : 0.35))
                                .frame(width: max(6, restEndX), height: 6)

                            // Peak window segment (sage/success green tint)
                            Rectangle()
                                .fill(theme.success.opacity(theme.isDark ? 0.55 : 0.45))
                                .frame(width: max(8, peakEndX - restEndX), height: 6)
                                .offset(x: restEndX)

                            // Current position marker
                            Circle()
                                .fill(theme.isStudio ? theme.ink : theme.primary)
                                .frame(width: 10, height: 10)
                                .overlay(
                                    Circle()
                                        .strokeBorder(theme.surface, lineWidth: 1.5)
                                )
                                .offset(x: dotX - 5)
                        }
                    }
                    .frame(height: 12)

                    HStack(spacing: 4) {
                        Text(restDaysLabel)
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text(peakDaysLabel)
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                        Spacer()
                        Text(strings("bean_v3_phase_decline_short"))
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }
                }
            }

            // 3-column aligned dates grid (zero 1pt wireframe borders, equal widths)
            HStack(spacing: 8) {
                dateCell(
                    label: strings("beans_purchased"),
                    value: formatDate(batch.purchasedOnEpochDay)
                )
                dateCell(
                    label: strings("beans_roasted"),
                    value: formatDate(effectiveRoastedDay)
                )
                dateCell(
                    label: strings("beans_opened"),
                    value: formatDate(effectiveOpenedDay)
                )
            }

            // Optional non-empty origin/roast specs (strictly hidden when empty)
            let specs = compactSpecs
            if !specs.isEmpty {
                HoyiHairlineDivider()
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(specs, id: \.0) { label, value in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(label)
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                            Spacer(minLength: 8)
                            Text(value)
                                .hoyiTypography(.caption, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                        }
                    }
                }
            }

            if let grindEvaluation,
               TodayBeanMenuPresentation.shouldShowDetailReferenceGrindCard(
                   recommendation: grindEvaluation.recommendation,
                   latestNextAdjustment: grindEvaluation.latestNextAdjustment
               ) {
                HoyiHairlineDivider()
                BeanReferenceGrindStrip(
                    recommendation: grindEvaluation.recommendation,
                    latestNextAdjustment: grindEvaluation.latestNextAdjustment,
                    language: strings.language,
                    photoWallpaper: photoWallpaper
                )
                .hoyiTypeBoundary()
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("beans_bento_freshness_card")
    }

    private func dateCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .hoyiTypography(.navBottomLabel, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(value)
                .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                .foregroundStyle(value == "—" ? theme.muted : theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func formatDate(_ epochDay: Int64?) -> String {
        guard let epochDay else { return "—" }
        let full = BeanCalendarDay.formatISO(epochDay: epochDay)
        if compact && full.count == 10 {
            return String(full.dropFirst(5))
        }
        return full
    }
}

// MARK: - Warm Light-Grey Reference Grind Strip (PR #385, shared by Detail Bento & Today Bean Menu)

/// Displays the full untruncated recommended grind setting, bilingual source attribution,
/// and up to 2 lines of the latest next-cup adjustment (`latestNextAdjustment`).
/// Always shown whenever data exists, even if front-card grind display is toggled off.
struct BeanReferenceGrindStrip: View {
    let recommendation: BeanGrindRecommendation?
    let latestNextAdjustment: String?
    let language: AppLanguage
    var photoWallpaper: Bool = false

    @Environment(\.hoyiTheme) private var theme

    private var warmFill: Color {
        if theme.isDark {
            return Color(.sRGB, red: 0.145, green: 0.145, blue: 0.155, opacity: photoWallpaper ? 0.88 : 1.0)
        }
        return Color(.sRGB, red: 0.953, green: 0.945, blue: 0.933, opacity: photoWallpaper ? 0.92 : 1.0)
    }

    var body: some View {
        let nextCupLine = TodayBeanMenuPresentation.formattedNextCupAdjustment(
            latestNextAdjustment,
            language: language
        )
        let shape = RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(TodayBeanMenuPresentation.detailReferenceGrindTitle(language: language))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)

                Spacer(minLength: 6)

                if let recommendation {
                    Text(TodayBeanMenuPresentation.sourceAttribution(for: recommendation.source, language: language))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.selected))
                        .lineLimit(1)
                }
            }

            if let recommendation {
                Text(verbatim: recommendation.displayText)
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let nextCupLine {
                if recommendation != nil {
                    HoyiHairlineDivider()
                }
                Text(nextCupLine)
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(shape.fill(warmFill))
        .overlay(shape.strokeBorder(theme.cardBorderStroke, lineWidth: 0.75))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("today_menu_detail_reference_grind_card")
    }
}

// MARK: - Card 3: Studio Monochrome Default Bean Control + Tail-Preserving Ledger (`VStack`)

struct BeanDefaultAndLedgerCard: View {
    let store: AppShellStore
    let balance: BatchBalance
    let isDisabledBatch: Bool
    let photoWallpaper: Bool
    let isBusy: Bool
    let onToggleDefault: (Bool) -> Void
    let onEditDefaultDose: () -> Void
    let onRevertShot: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var isCurrentDefaultBean: Bool {
        store.defaultBeanConfig?.beanId == balance.batch.bean.id
    }

    private var otherDefaultBeanName: String? {
        guard let cfg = store.defaultBeanConfig, cfg.beanId != balance.batch.bean.id else { return nil }
        if let custom = store.beanMetadataSnapshot.beans[cfg.beanId]?.displayName.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return custom
        }
        return store.beanBalances.first(where: { $0.batch.bean.id == cfg.beanId })?.batch.bean.name
    }

    private var effectiveDefaultDoseMg: Int64 {
        let configured = isCurrentDefaultBean ? store.defaultBeanConfig?.doseMg : nil
        let beanDefault = store.beanMetadataSnapshot.beans[balance.batch.bean.id]?.defaultDoseMg
        return DefaultBeanResolver.resolveDoseMg(configuredDoseMg: configured, lastDoseMg: beanDefault)
    }

    private var batchEvents: [InventoryEvent] {
        Array(
            store.beanInventoryEvents
                .filter { $0.batchId == balance.batch.id }
                .reversed()
                .prefix(8)
        )
    }

    private var defaultSubtitleText: String {
        if isCurrentDefaultBean {
            return strings.bi(
                "正常萃取完成后自动扣豆，空放冲洗不扣减",
                "Auto-deducts after valid shots; rinses are ignored"
            )
        }
        if isDisabledBatch {
            return strings.bi(
                "当前批次已归档或停用，取消归档后可设为默认豆",
                "Batch is archived or inactive; restore it before setting as default"
            )
        }
        if let other = otherDefaultBeanName {
            return strings.format("dose_set_default_replace_hint", other)
        }
        return strings.bi(
            "开启后自动带入萃取，无须每次手动备豆",
            "Auto-applied on brew start without manual dose prep"
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top section: Studio monochrome default bean switch + default dose capsule
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(strings("default_bean_toggle_label"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(defaultSubtitleText)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    if isCurrentDefaultBean {
                        Button(action: onEditDefaultDose) {
                            HStack(spacing: 4) {
                                Text(strings.format("default_bean_dose_chip", BeanQuantity.formatGrams(effectiveDefaultDoseMg)))
                                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                    .monospacedDigit()
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        }
                        .buttonStyle(.hoyiSubtle(shape: .capsule))
                        .disabled(isBusy)
                        .accessibilityIdentifier("beans_default_dose_chip")
                    }

                    Toggle(
                        strings("default_bean_toggle_label"),
                        isOn: Binding(
                            get: { isCurrentDefaultBean },
                            set: { onToggleDefault($0) }
                        )
                    )
                    .labelsHidden()
                    .toggleStyle(StudioMonochromeToggleStyle())
                    .disabled(isBusy || (!isCurrentDefaultBean && isDisabledBatch))
                    .accessibilityLabel(strings("default_bean_toggle_label"))
                    .accessibilityIdentifier("beans_default_bean_toggle")
                }
            }

            HoyiHairlineDivider()

            // Bottom section: Recent ledger with tail-preserving attribution (`VStack`, NEVER `LazyVStack`)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(strings("beans_ledger_title"))
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    Spacer(minLength: 6)
                    Text(strings.bi("自动过滤冲洗", "Rinses filtered"))
                        .hoyiTypography(.navBottomLabel, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }

                if batchEvents.isEmpty {
                    Text(strings("beans_ledger_empty"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(batchEvents, id: \.eventId) { event in
                            BeanLedgerEventRow(
                                event: event,
                                formatted: store.formatBeanLedgerReason(event),
                                revertibleShotId: revertibleShotId(for: event),
                                language: store.language,
                                photoWallpaper: photoWallpaper,
                                onRevertShot: onRevertShot
                            )
                        }
                    }
                }
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("beans_bento_default_ledger_card")
    }

    private func revertibleShotId(for event: InventoryEvent) -> String? {
        guard event.kind == .consume,
              event.eventId.hasPrefix(BeanLedgerReasonFormatter.shotDosePrefix) else {
            return nil
        }
        let shotId = String(event.eventId.dropFirst(BeanLedgerReasonFormatter.shotDosePrefix.count))
        guard !shotId.isEmpty,
              let journal = store.brewJournalEntries[shotId],
              journal.notes.doseMg != nil else {
            return nil
        }
        return shotId
    }
}

private struct BeanLedgerEventRow: View {
    let event: InventoryEvent
    let formatted: BeanLedgerReasonFormatter.Formatted
    let revertibleShotId: String?
    let language: AppLanguage
    let photoWallpaper: Bool
    let onRevertShot: (String) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var signedGramsText: String {
        let absText = BeanQuantity.formatGrams(abs(event.deltaMg))
        if event.deltaMg > 0 { return "+\(absText) g" }
        if event.deltaMg < 0 { return "-\(absText) g" }
        return "0 g"
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                // Tail-preserving layout: `primary` truncates cleanly while `suffix` (`· 拨杆`) NEVER clips.
                HStack(spacing: 4) {
                    Text(formatted.primary)
                        .hoyiTypography(.auxiliary, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(0)

                    if let suffix = formatted.suffix, !suffix.isEmpty {
                        Text(suffix.trimmingCharacters(in: .whitespaces))
                            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.selected))
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                    }
                }

                if let timestampMs = event.occurredAtEpochMs {
                    Text(formattedTimestamp(timestampMs))
                        .hoyiTypography(.navBottomLabel, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(signedGramsText)
                .hoyiNumericReadout(.auxiliary, weightOverride: 700, rounded: false)
                .foregroundStyle(event.deltaMg < 0 ? theme.ink : theme.success)
                .fixedSize(horizontal: true, vertical: false)

            if let shotId = revertibleShotId {
                Button {
                    onRevertShot(shotId)
                } label: {
                    Text(strings.bi("退豆", "Revert"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .capsule))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func formattedTimestamp(_ ms: Int64) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.locale = Locale(identifier: language.rawValue)
        return formatter.string(from: Date(timeIntervalSince1970: Double(ms) / 1_000.0))
    }
}

// MARK: - Detail Dose Preparation & Secondary Actions Card

struct BeanDetailDoseAndActionsCard: View {
    let store: AppShellStore
    let balance: BatchBalance
    @Binding var doseDraftGrams: String
    let canPrepareDose: Bool
    let isBusy: Bool
    let isHiddenInMenu: Bool
    let isHold: Bool
    let isHoldShown: Bool
    let isFinishedOrArchived: Bool
    let brewNotes: String
    let remark: String
    let photoWallpaper: Bool
    let onPrepareDose: () -> Void
    let onOpenPrepareSheet: () -> Void
    let onOpenAdjustStock: () -> Void
    let onToggleHiddenInMenu: () -> Void
    let onToggleHoldInMenu: () -> Void
    let onMarkDoneOrRestore: () -> Void
    let onRequestDeleteBatch: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var parsedDoseDraftMg: Int64? {
        try? BeanQuantity.parseGrams(doseDraftGrams)
    }

    private var isCurrentDefaultBean: Bool {
        store.defaultBeanConfig?.beanId == balance.batch.bean.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Inline 1-tap Prepare Dose + Adjust Stock primary row
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    TextField("18", text: $doseDraftGrams)
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.plain)
                        .hoyiNumericReadout(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 58)
                        .frame(minHeight: 48)
                    Text("g")
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.muted)
                }
                .padding(.horizontal, 10)
                .hoyiSurface(.inputField, photoWallpaper: photoWallpaper)

                Button(action: onPrepareDose) {
                    Text(strings.bi("备豆", "Prepare"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(!canPrepareDose || isBusy)
                .accessibilityIdentifier("beans_prepare_dose_button")

                Button(action: onOpenAdjustStock) {
                    Text(strings("beans_adjust"))
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 12)
                        .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isBusy)
                .accessibilityIdentifier("beans_adjust_stock_button")
            }

            if let mg = parsedDoseDraftMg, mg > 0 {
                let projected = balance.balanceMg - mg
                Text(strings.format(
                    "dose_balance_preview",
                    BeanQuantity.formatGrams(balance.balanceMg),
                    BeanQuantity.formatGrams(max(0, projected))
                ))
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(projected >= 0 ? theme.muted : theme.alarm)
                .monospacedDigit()
            }

            // Default bean hint & secondary options row
            HStack(spacing: 8) {
                Button(action: onOpenPrepareSheet) {
                    HStack(spacing: 5) {
                        Image(systemName: "cup.and.saucer")
                            .font(.system(size: 13, weight: .medium))
                        Text(isCurrentDefaultBean
                            ? strings("dose_set_default_already")
                            : strings.bi("备豆单 / 默认豆选项", "Prepare / Default"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("beans_open_prepare_sheet_button")

                Button(action: onToggleHiddenInMenu) {
                    HStack(spacing: 5) {
                        Image(systemName: isHiddenInMenu ? "eye" : "eye.slash")
                            .font(.system(size: 13, weight: .medium))
                        Text(isHiddenInMenu
                            ? strings.bi("豆单：显示", "Show Menu")
                            : strings.bi("豆单：隐藏", "Hide Menu"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            if isHold {
                Button(action: onToggleHoldInMenu) {
                    HStack(spacing: 6) {
                        Image(systemName: "snowflake")
                            .font(.system(size: 13, weight: .medium))
                        Text(isHoldShown
                            ? strings.bi("今日豆单：收起在途/冷冻", "Hide Hold Batch on Menu")
                            : strings.bi("今日豆单：展示在途/冷冻", "Show Hold Batch on Menu"))
                            .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            }

            HoyiHairlineDivider()

            HStack(spacing: 8) {
                Button(action: onMarkDoneOrRestore) {
                    HStack(spacing: 5) {
                        Image(systemName: isFinishedOrArchived ? "arrow.uturn.backward.circle" : "checkmark.circle")
                            .font(.system(size: 13, weight: .medium))
                        Text(isFinishedOrArchived
                            ? strings.bi("恢复在库", "Restore to Stock")
                            : strings.bi("标记喝完", "Mark Finished"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isBusy)
                .accessibilityIdentifier(isFinishedOrArchived ? "beans_restore_batch_button" : "beans_mark_done_button")

                Button(action: onRequestDeleteBatch) {
                    HStack(spacing: 5) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .medium))
                        Text(strings.bi("删除批次", "Delete Batch"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .disabled(isBusy)
                .accessibilityIdentifier("beans_delete_batch_button")
            }

            if !brewNotes.isEmpty || !remark.isEmpty {
                HoyiHairlineDivider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings("bean_v3_brew_notes"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    if !brewNotes.isEmpty {
                        Text(brewNotes)
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !remark.isEmpty {
                        Text(remark)
                            .hoyiTypography(.caption)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
    }
}
