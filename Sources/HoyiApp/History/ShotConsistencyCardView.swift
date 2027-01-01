import HoyiData
import HoyiPresentation
import SwiftUI

/// Compact single-shot or dual-shot extraction consistency scorecard.
///
/// - When `report.baselineKind == .insufficientBaseline` or `report.score == nil`, honestly renders
///   `"—"` with calm barista-friendly pending copy and NEVER fabricates a numeric score.
/// - When scored, displays a `0–100` numeric badge, localized baseline provenance pill, and the
///   4 weighted drift attribution factors (`preinfusion`, `peak_pressure`, `resistance_stability`,
///   `finish_flow_and_time`) in a non-lazy `VStack` / `HStack` layout (strictly zero `LazyVGrid`).
struct ShotConsistencyCardView: View {
    let report: ShotConsistencyReport
    let photoWallpaper: Bool
    var compactLandscape: Bool = false
    var accessibilityContainerId: String = "history_consistency_card"

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(
        report: ShotConsistencyReport,
        photoWallpaper: Bool,
        compactLandscape: Bool = false,
        accessibilityContainerId: String = "history_consistency_card"
    ) {
        self.report = report
        self.photoWallpaper = photoWallpaper
        self.compactLandscape = compactLandscape
        self.accessibilityContainerId = accessibilityContainerId
    }

    private var isZh: Bool {
        strings.language == .chinese
    }

    private var isPendingBaseline: Bool {
        report.baselineKind == .insufficientBaseline || report.score == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isPendingBaseline {
                ConsistencyInsufficientBaselineView(
                    accessibilityContainerId: accessibilityContainerId
                )
                .hoyiTypeBoundary()
            } else if let score = report.score {
                ConsistencyHeaderSummaryRow(
                    score: score,
                    report: report,
                    isZh: isZh,
                    accessibilityContainerId: accessibilityContainerId
                )
                .hoyiTypeBoundary()

                if !report.factors.isEmpty {
                    ConsistencyFactorsGridView(
                        factors: report.factors,
                        isZh: isZh,
                        compactLandscape: compactLandscape,
                        photoWallpaper: photoWallpaper,
                        accessibilityContainerId: accessibilityContainerId
                    )
                    .hoyiTypeBoundary()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityContainerId)
        .hoyiTypeBoundary()
    }
}

// MARK: - Pending / Insufficient Baseline State

private struct ConsistencyInsufficientBaselineView: View {
    let accessibilityContainerId: String

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(spacing: 1) {
                Text(verbatim: "—")
                    .hoyiNumericReadout(.section, weightOverride: 700)
                    .foregroundStyle(theme.muted)
                    .accessibilityIdentifier("\(accessibilityContainerId)_score")
                Text(strings.bi("复现度", "Score"))
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
            }
            .frame(minWidth: 56, minHeight: 50)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(theme.surface.opacity(theme.isDark ? 0.55 : 0.85))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi(
                    "待建立基准（再萃 1 杯可评分）",
                    "Baseline Pending (1 More Shot Needed)"
                ))
                .hoyiTypography(.action, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)

                Text(strings.bi(
                    "同曲线再完成 1 杯萃取，或先钉选 1 杯同曲线 Ghost 标杆，即可自动量化复现度与四项漂移归因。",
                    "Pull one more complete shot on this curve, or pin a same-curve Ghost benchmark, to unlock consistency scoring and drift breakdown."
                ))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Scored Header Summary Row

private struct ConsistencyHeaderSummaryRow: View {
    let score: Int
    let report: ShotConsistencyReport
    let isZh: Bool
    let accessibilityContainerId: String

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var scoreColor: Color {
        ConsistencyScorePalette.color(for: score, theme: theme)
    }

    private var headlineTitle: String {
        if report.baselineKind == .comparisonShot {
            return strings.bi("A / B 复现度", "A vs B Consistency")
        }
        return strings.bi("萃取复现度", "Extraction Consistency")
    }

    private var tierLabel: String {
        if score >= 85 {
            return strings.bi("稳定贴合", "Consistent")
        }
        if score >= 65 {
            return strings.bi("轻度漂移", "Mild Drift")
        }
        return strings.bi("明显漂移", "Notable Drift")
    }

    private var baselineIconName: String {
        switch report.baselineKind {
        case .pinnedGhost:
            return "pin.fill"
        case .recentCurveMedian:
            return "chart.bar.doc.horizontal"
        case .comparisonShot:
            return "arrow.left.arrow.right"
        case .insufficientBaseline:
            return "hourglass"
        }
    }

    private var baselineTint: Color {
        switch report.baselineKind {
        case .pinnedGhost:
            return theme.primary
        case .comparisonShot:
            return theme.pressure
        case .recentCurveMedian, .insufficientBaseline:
            return theme.muted
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text(verbatim: "\(score)")
                        .hoyiNumericReadout(.metricHero, weightOverride: 700)
                        .foregroundStyle(scoreColor)
                        .accessibilityIdentifier("\(accessibilityContainerId)_score")
                }
                Text(verbatim: "/100")
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }
            .frame(minWidth: 62, minHeight: 54)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(scoreColor.opacity(theme.isDark ? 0.18 : 0.11))
            )
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(scoreColor.opacity(theme.isDark ? 0.45 : 0.32), lineWidth: 0.75)
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(headlineTitle)
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)

                    Text(tierLabel)
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(scoreColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            Capsule(style: .continuous)
                                .fill(scoreColor.opacity(theme.isDark ? 0.20 : 0.12))
                        )
                }

                HStack(spacing: 5) {
                    Image(systemName: baselineIconName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(baselineTint)
                    Text(verbatim: report.baselineLabel(localeIsZh: isZh))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.surface.opacity(theme.isDark ? 0.65 : 0.90))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
                )
                .accessibilityIdentifier("\(accessibilityContainerId)_baseline_pill")
            }

            Spacer(minLength: 0)
        }
    }
}

// MARK: - Non-Lazy 4-Factor Breakdown Grid

private struct ConsistencyFactorsGridView: View {
    let factors: [ConsistencyFactorScore]
    let isZh: Bool
    let compactLandscape: Bool
    let photoWallpaper: Bool
    let accessibilityContainerId: String

    var body: some View {
        if compactLandscape {
            let rows: [[ConsistencyFactorScore]] = stride(from: 0, to: factors.count, by: 2).map { idx in
                Array(factors[idx..<min(idx + 2, factors.count)])
            }
            VStack(spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(row) { factor in
                            ConsistencyFactorRowView(
                                factor: factor,
                                isZh: isZh,
                                photoWallpaper: photoWallpaper,
                                accessibilityContainerId: accessibilityContainerId
                            )
                            .hoyiTypeBoundary()
                        }
                        if row.count == 1 {
                            Color.clear.frame(maxWidth: .infinity, minHeight: 1)
                        }
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                ForEach(factors) { factor in
                    ConsistencyFactorRowView(
                        factor: factor,
                        isZh: isZh,
                        photoWallpaper: photoWallpaper,
                        accessibilityContainerId: accessibilityContainerId
                    )
                    .hoyiTypeBoundary()
                }
            }
        }
    }
}

private struct ConsistencyFactorRowView: View {
    private static let posix = Locale(identifier: "en_US_POSIX")

    let factor: ConsistencyFactorScore
    let isZh: Bool
    let photoWallpaper: Bool
    let accessibilityContainerId: String

    @Environment(\.hoyiTheme) private var theme

    private var barColor: Color {
        ConsistencyScorePalette.color(for: factor.score, theme: theme)
    }

    private var factorIconName: String {
        switch factor.id {
        case ConsistencyFactorScore.FactorID.preinfusion:
            return "drop.halffull"
        case ConsistencyFactorScore.FactorID.peakPressure:
            return "gauge.with.dots.needle.67percent"
        case ConsistencyFactorScore.FactorID.resistanceStability:
            return "waveform.path.ecg"
        case ConsistencyFactorScore.FactorID.finishFlowAndTime:
            return "timer"
        default:
            return "slider.horizontal.3"
        }
    }

    private var formattedDeltaText: String? {
        guard let raw = factor.deltaValue, raw.isFinite else { return nil }
        let clean = raw == -0.0 ? 0.0 : raw
        switch factor.unit {
        case "bar/(mL/s)":
            return "Δ \(String(format: "%+.2f", locale: Self.posix, clean))"
        case "bar":
            return "\(String(format: "%+.2f", locale: Self.posix, clean)) bar"
        case "mL":
            return "\(String(format: "%+.1f", locale: Self.posix, clean)) mL"
        default:
            let num = String(format: "%+.1f", locale: Self.posix, clean)
            return factor.unit.isEmpty ? num : "\(num)\(factor.unit)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: factorIconName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(barColor)

                Text(verbatim: factor.title(localeIsZh: isZh))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                if let deltaText = formattedDeltaText {
                    Text(verbatim: deltaText)
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.innerCellFill)
                        )
                }

                Text(verbatim: "\(factor.score)")
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(barColor)
                    .monospacedDigit()
                    .frame(minWidth: 24, alignment: .trailing)
            }

            ConsistencyProgressTrack(
                fraction: Double(min(100, max(0, factor.score))) / 100.0,
                fillColor: barColor,
                trackColor: theme.border.opacity(theme.isDark ? 0.50 : 0.38)
            )
            .frame(height: 5)

            Text(verbatim: factor.summary(localeIsZh: isZh))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(accessibilityContainerId)_factor_\(factor.id)")
    }
}

private struct ConsistencyProgressTrack: View {
    let fraction: Double
    let fillColor: Color
    let trackColor: Color

    var body: some View {
        Canvas { context, size in
            let radius = size.height * 0.5
            let trackRect = CGRect(origin: .zero, size: size)
            context.fill(
                Path(roundedRect: trackRect, cornerRadius: radius),
                with: .color(trackColor)
            )

            let clamped = CGFloat(min(max(fraction.isFinite ? fraction : 0.0, 0.0), 1.0))
            if clamped > 0 {
                let fillWidth = max(size.height, size.width * clamped)
                let fillRect = CGRect(x: 0, y: 0, width: min(size.width, fillWidth), height: size.height)
                context.fill(
                    Path(roundedRect: fillRect, cornerRadius: radius),
                    with: .color(fillColor)
                )
            }
        }
        .allowsHitTesting(false)
    }
}

private enum ConsistencyScorePalette {
    static func color(for score: Int, theme: HoyiTheme) -> Color {
        if score >= 85 {
            return theme.success
        }
        if score >= 65 {
            return theme.preheatAmber
        }
        return theme.alarm
    }
}
