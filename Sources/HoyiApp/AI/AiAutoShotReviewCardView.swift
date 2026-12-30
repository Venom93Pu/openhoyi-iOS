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
    let onOpenDeepAnalysis: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var sourcePillText: String {
        if isMockMode {
            return strings.bi("离线演示 · 仅实测曲线", "Mock Demo · Measured Only")
        }
        if let activeProfileName, !activeProfileName.isEmpty {
            return strings.bi("\(activeProfileName) · 仅实测曲线", "\(activeProfileName) · Measured Only")
        }
        return strings.bi("仅实测曲线", "Measured Curve Only")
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

            Button(action: onOpenDeepAnalysis) {
                HStack(spacing: 6) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.system(size: 14, weight: .semibold))
                    Text(strings.bi("AI 深入分析本杯", "Analyze This Shot with AI"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("history_ai_deep_analysis_button")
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
                        "本杯自动点评未能生成（服务响应异常或未通过格式校验），为避免额外扣费不会自动重试。你可以直接点击下方由 AI 助手深入分析本杯。",
                        "Automatic review could not be generated for this shot and will not auto-retry. Tap below to analyze this shot directly with HOYI.AI."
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
                        "本杯自动点评结果未确认（可能因切换配置、备份恢复或网络中断），为避免重复计费已停止重发。你可以直接点击下方展开深入分析。",
                        "Automatic review outcome was not confirmed (e.g. after switching configuration, restore, or disconnect) and will not auto-resend. Tap below for full AI analysis."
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
                "本杯暂无自动点评记录（可在 HOYI.AI 设置中开启出杯后自动点评）。点击下方可随时针对本杯曲线与参数展开深入分析。",
                "No automatic review recorded for this shot. Tap below anytime to run an in-depth HOYI.AI analysis scoped to this exact shot."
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
