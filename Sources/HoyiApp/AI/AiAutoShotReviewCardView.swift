import HoyiAI
import HoyiData
import HoyiPresentation
import SwiftUI

/// Inline 3-line structured automatic shot review card embedded in `HistoryListAndDetailView`
/// (between sample curve replay and personal review) and reused inside `ExtractionView`'s
/// post-shot completion review sheet.
///
/// Locked semantic row accents:
/// - Line 1 (Highlight / 亮点): Green `#0B9D70` / `#39D4A0` (`theme.success`)
/// - Line 2 (Deviation / 偏差): Amber `#E58517` / `#F5A63A` (`theme.preheatAmber`)
/// - Line 3 (Next Cup / 下一杯建议): Pressure Blue `#2B62D6` / `#6CA0FF` (`theme.pressure`)
///
/// Strictly displays natural-language copy for all 4 ledger states with ZERO internal enum jargon.
struct AiAutoShotReviewCardView: View {
    let shotId: String
    let reviewResult: ShotReviewResult?
    let activeProfileName: String?
    let isMockMode: Bool
    var photoWallpaper: Bool = false
    var hasShareableReport: Bool = false
    let onOpenDeepAnalysis: () -> Void
    var onShareReport: (() -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var canShareReport: Bool {
        guard onShareReport != nil else { return false }
        if hasShareableReport { return true }
        if let result = reviewResult,
           result.status == .ready,
           let text = result.text?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            return true
        }
        return false
    }

    private var sourcePillText: String {
        if isMockMode {
            return strings.bi("模拟演示 · 仅曲线数据", "Demo · Curve Only")
        }
        if let activeProfileName, !activeProfileName.isEmpty {
            return strings.bi("\(activeProfileName) · 仅曲线数据", "\(activeProfileName) · Curve Only")
        }
        return strings.bi("仅曲线数据", "Curve Only")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text(strings.bi("AI 自动单杯点评", "AI Automatic Shot Review"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                Text(sourcePillText)
                    .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(theme.surface))
            }

            statusContentBody

            HStack(spacing: 10) {
                Button(action: onOpenDeepAnalysis) {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                            .font(.system(size: 14, weight: .semibold))
                        Text(strings.bi("用 HOYI.AI 分析本杯", "Analyze This Shot with AI"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("history_ai_deep_analysis_button")

                if canShareReport, let onShareReport {
                    Button(action: onShareReport) {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .semibold))
                            Text(strings.bi("分享报告", "Share"))
                                .hoyiTypography(.action, weightOverride: 550, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("history_ai_share_report_button")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_ai_review_card")
    }

    @ViewBuilder
    private var statusContentBody: some View {
        if let result = reviewResult {
            switch result.status {
            case .ready:
                let lines = Self.extractLines(from: result.text)
                if lines.count >= 3 {
                    VStack(alignment: .leading, spacing: 8) {
                        structuredReviewRow(
                            badge: strings.bi("亮点", "Highlight"),
                            text: lines[0],
                            accent: theme.success
                        )
                        structuredReviewRow(
                            badge: strings.bi("偏差", "Deviation"),
                            text: lines[1],
                            accent: theme.preheatAmber
                        )
                        structuredReviewRow(
                            badge: strings.bi("下一杯建议", "Next Cup"),
                            text: lines[2],
                            accent: theme.pressure
                        )
                    }
                } else if let text = result.text, !text.isEmpty {
                    Text(text)
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .pending:
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text(strings.bi(
                        "正在基于本杯实测曲线生成自动点评，请稍候…",
                        "Generating automatic review from this shot's measured curve…"
                    ))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)

            case .failed:
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(strings.bi(
                        "本次自动点评未能生成，为避免额外计费不会自动重试。可点击下方让 HOYI.AI 分析本杯。",
                        "Automatic review couldn't be generated and won't auto-retry. Tap below to analyze this shot with HOYI.AI."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)

            case .unknown:
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(strings.bi(
                        "本次自动点评中断未能确认，为避免重复计费不会重发。可点击下方让 HOYI.AI 分析本杯。",
                        "Automatic review was interrupted and won't resend. Tap below to analyze this shot with HOYI.AI."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }
        } else {
            Text(strings.bi(
                "本杯暂无自动点评（可在设置中开启出杯后自动点评）。点击下方可让 HOYI.AI 分析本杯。",
                "No automatic review yet. Enable it in settings, or tap below to analyze this shot with HOYI.AI."
            ))
            .hoyiTypography(.caption)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func structuredReviewRow(badge: String, text: String, accent: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Capsule(style: .continuous)
                .fill(accent)
                .frame(width: 3.5)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(badge)
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .foregroundStyle(accent)
                Text(text)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: 10, photoWallpaper: photoWallpaper)
    }

    private static func extractLines(from raw: String?) -> [String] {
        guard let raw else { return [] }
        return raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
