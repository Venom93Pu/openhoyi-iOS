@preconcurrency import AVFoundation
import Foundation
import HoyiData
import HoyiPresentation
import Observation
import Photos
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Request emitted by `LiveExtractionCanvasChart`'s `HorizontalChartScrubOverlay` to seek
/// `ShotVideoPlaybackPanelView` without triggering a playback-to-chart feedback loop.
struct ShotVideoScrubSeekRequest: Equatable, Sendable {
    let id: UInt64
    let elapsedMs: Int64
}

/// Collapsible, curve-synchronized `AVPlayer` playback panel for bottomless-portafilter
/// extraction clips inside `HistoryListAndDetailView` (`history_shot_video_panel`).
///
/// Key invariants:
/// - Bidirectional sync with `LiveExtractionCanvasChart`:
///   - Video playback (~30 Hz periodic observer, `0.5×` / `1×` toggle) publishes
///     `externalCursorElapsedMs = videoTimeMs + record.effectiveVideoStartOffsetMs`.
///   - Incoming chart scrub pauses active playback and performs throttled 100ms-tolerance
///     `AVPlayer.seek` mapped via `max(0, elapsedMs - record.effectiveVideoStartOffsetMs)`.
/// - Manual offset nudge (`-0.5s` / `+0.5s` + confirm) persists via `ShotMediaStore` and
///   updates the synced cursor immediately.
/// - Handles `.pendingDownload` / `.failed` records with a one-tap retry card, Pin/Unpin with
///   explicit 30-day rolling-cache guidance and `pinBudgetExceeded` messaging, Photos export
///   (`NSPhotoLibraryAddUsageDescription`), and Delete Video Only.
struct ShotVideoPlaybackPanelView: View {
    @Bindable var store: AppShellStore
    let shotId: String
    let record: ShotMediaRecord
    let videoURL: URL?
    let samples: [ShotPoint]
    let shotDurationMs: Int64
    let compactLandscape: Bool
    let photoWallpaper: Bool
    let scrubSeekRequest: ShotVideoScrubSeekRequest?
    var reviewMoments: [ShotReviewVideoMoment] = []
    var externalSeekRequest: ShotVideoSeekCommand? = nil
    var onOpenKeyframeLightbox: (() -> Void)? = nil
    let onPlaybackElapsedMsChanged: (Int64?) -> Void

    @State private var controller = ShotVideoPlaybackController()
    @State private var pendingExternalSeek: ShotVideoSeekCommand? = nil
    @State private var isExpanded: Bool = true
    @State private var isWorking: Bool = false
    @State private var isAutoAligning: Bool = false
    @State private var showAlignmentStudio: Bool = false
    @State private var isRetryingDownload: Bool = false
    @State private var isExportingToPhotos: Bool = false
    @State private var confirmDeleteVideo: Bool = false
    @State private var feedbackMessage: String? = nil
    @State private var feedbackIsError: Bool = false
    @State private var hapticSelectionTick: Int = 0
    @State private var hapticSuccessTick: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var videoLoadKey: String {
        "\(shotId)|\(record.transferState.rawValue)|\(videoURL?.path ?? "")|\(record.sha256)"
    }

    private var effectiveDurationMs: Int64 {
        max(controller.durationMs, record.durationMs)
    }

    private var syncedShotElapsedMs: Int64 {
        controller.currentVideoTimeMs + record.effectiveVideoStartOffsetMs
    }

    private var activeDiagnosisMoment: ShotReviewVideoMoment? {
        guard record.calibrationState == .calibrated, !reviewMoments.isEmpty else {
            return nil
        }
        let currentMs = syncedShotElapsedMs
        let candidates = reviewMoments.filter { abs(currentMs - $0.shotElapsedMs) <= 1_200 }
        guard !candidates.isEmpty else { return nil }
        return candidates.min { lhs, rhs in
            let dl = abs(currentMs - lhs.shotElapsedMs)
            let dr = abs(currentMs - rhs.shotElapsedMs)
            if dl != dr { return dl < dr }
            return Self.tonePriority(lhs.tone) > Self.tonePriority(rhs.tone)
        }
    }

    private static func tonePriority(_ tone: ShotReviewMomentTone) -> Int {
        switch tone {
        case .deviation: return 3
        case .highlight: return 2
        case .neutral: return 1
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow
                .hoyiTypeBoundary()

            if isExpanded {
                if record.transferState == .ready, let videoURL {
                    readyPlaybackBody(videoURL: videoURL)
                        .hoyiTypeBoundary()
                } else {
                    pendingOrFailedBody
                        .hoyiTypeBoundary()
                }

                if let feedbackMessage, !feedbackMessage.isEmpty {
                    feedbackBanner(feedbackMessage, isError: feedbackIsError)
                        .hoyiTypeBoundary()
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.cardRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_shot_video_panel")
        .hoyiHaptic(.selection, trigger: hapticSelectionTick)
        .hoyiHaptic(.success, trigger: hapticSuccessTick)
        .task(id: videoLoadKey) {
            feedbackMessage = nil
            feedbackIsError = false
            controller.onPlaybackVideoTimeMs = { videoTimeMs in
                let latestOffset = store.mediaRecord(forShotId: shotId)?.effectiveVideoStartOffsetMs
                    ?? record.effectiveVideoStartOffsetMs
                onPlaybackElapsedMsChanged(videoTimeMs + latestOffset)
            }
            if record.transferState == .ready, let videoURL {
                await controller.load(url: videoURL, fallbackDurationMs: record.durationMs)
                if let pending = pendingExternalSeek {
                    pendingExternalSeek = nil
                    applyExternalSeek(pending)
                }
            } else {
                pendingExternalSeek = nil
                controller.teardown()
            }
        }
        .onChange(of: scrubSeekRequest) { _, next in
            guard let next, record.transferState == .ready else { return }
            let targetVideoMs = max(Int64(0), next.elapsedMs - record.effectiveVideoStartOffsetMs)
            controller.seekFromExternalScrub(videoTimeMs: targetVideoMs)
        }
        .onChange(of: externalSeekRequest) { _, next in
            guard let next, record.transferState == .ready else { return }
            if !isExpanded {
                withAnimation(HoyiMotion.quickFade) {
                    isExpanded = true
                }
            }
            if controller.isLoaded {
                applyExternalSeek(next)
            } else {
                pendingExternalSeek = next
            }
        }
        .onDisappear {
            pendingExternalSeek = nil
            controller.teardown()
        }
        .sheet(isPresented: $showAlignmentStudio) {
            if let videoURL {
                ShotVideoAlignmentSheetView(
                    store: store,
                    shotId: shotId,
                    record: store.mediaRecord(forShotId: shotId) ?? record,
                    videoURL: videoURL,
                    samples: samples,
                    shotDurationMs: shotDurationMs,
                    initialVideoTimeMs: controller.currentVideoTimeMs,
                    photoWallpaper: photoWallpaper,
                    onCommitted: { updated, lastVideoMs in
                        controller.seekFromExternalScrub(videoTimeMs: lastVideoMs)
                        onPlaybackElapsedMsChanged(lastVideoMs + updated.effectiveVideoStartOffsetMs)
                        feedbackMessage = strings.bi(
                            "已保存同屏校准（微调 \(Self.formatOffsetSeconds(updated.manualOffsetAdjustMs))）。",
                            "Saved timeline alignment (\(Self.formatOffsetSeconds(updated.manualOffsetAdjustMs)))."
                        )
                        feedbackIsError = false
                    }
                )
                .presentationDetents([.large])
            }
        }
        .confirmationDialog(
            strings.bi("仅删除萃取录像？", "Delete Extraction Video Only?"),
            isPresented: $confirmDeleteVideo,
            titleVisibility: .visible
        ) {
            Button(strings.bi("删除录像（保留曲线与笔记）", "Delete Video Only"), role: .destructive) {
                Task { await performDeleteVideoOnly() }
            }
            Button(strings.bi("取消", "Cancel"), role: .cancel) {}
        } message: {
            Text(strings.bi(
                "仅移除本杯视频与关键帧缓存；萃取曲线、采样数据、AI 点评与个人品鉴笔记都会完整保留。",
                "Removes only the recorded video and keyframe cache. Shot telemetry, AI reviews, and tasting notes remain untouched."
            ))
        }
    }

    // MARK: - Header Row (Collapsible)

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: record.transferState == .ready ? "video.fill" : "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(record.transferState == .ready ? theme.pressure : theme.preheatAmber)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(strings.bi("无底萃取录像", "Bottomless Extraction Video"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)

                    if record.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.primary)
                    }

                    if record.transferState == .ready && record.calibrationState == .uncalibrated {
                        Text(strings.bi("待校准", "Uncalibrated"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.preheatAmber)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14))
                            )
                            .accessibilityIdentifier("history_video_uncalibrated_badge")
                    } else if record.transferState == .ready && record.alignmentMethod == .visualAuto {
                        Text(strings.bi("已智能对齐", "Auto-Aligned"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.success)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(theme.success.opacity(theme.isDark ? 0.22 : 0.14))
                            )
                            .accessibilityIdentifier("history_video_auto_aligned_badge")
                    }
                }

                Text(metadataSubtitle)
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                hapticSelectionTick &+= 1
                withAnimation(HoyiMotion.quickFade) {
                    isExpanded.toggle()
                }
                if !isExpanded {
                    controller.pause()
                }
            } label: {
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .accessibilityLabel(
                isExpanded
                    ? strings.bi("收起录像面板", "Collapse Video Panel")
                    : strings.bi("展开录像面板", "Expand Video Panel")
            )
            .accessibilityIdentifier("history_video_collapse_toggle")
        }
    }

    private var metadataSubtitle: String {
        var parts: [String] = []
        if !record.sourceDisplayName.isEmpty {
            parts.append(record.sourceDisplayName)
        }
        if record.durationMs > 0 {
            parts.append(Self.formatDurationSeconds(record.durationMs))
        }
        let dims = record.effectiveDisplayDimensions
        if dims.width > 0 && dims.height > 0 {
            parts.append("\(dims.width)×\(dims.height)")
        }
        if record.sizeBytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: record.sizeBytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Ready Video Playback Body

    @ViewBuilder
    private func readyPlaybackBody(videoURL: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            videoViewport
                .hoyiTypeBoundary()

            if record.calibrationState == .calibrated,
               !reviewMoments.isEmpty,
               effectiveDurationMs > 0 {
                ShotVideoMomentTimelineBar(
                    moments: reviewMoments,
                    currentVideoTimeMs: controller.currentVideoTimeMs,
                    durationMs: effectiveDurationMs,
                    activeMomentId: activeDiagnosisMoment?.id,
                    photoWallpaper: photoWallpaper,
                    onSeekVideoTimeMs: { targetMs in
                        hapticSelectionTick &+= 1
                        controller.seekPrecise(videoTimeMs: targetMs)
                    },
                    onSelectMoment: { moment in
                        hapticSelectionTick &+= 1
                        let latestOffset = store.mediaRecord(forShotId: shotId)?.effectiveVideoStartOffsetMs
                            ?? record.effectiveVideoStartOffsetMs
                        let targetVideoMs = max(Int64(0), moment.shotElapsedMs - latestOffset)
                        controller.seekAndPlay(videoTimeMs: targetVideoMs, playbackRate: 0.5)
                    }
                )
                .hoyiTypeBoundary()
            }

            transportBar
                .hoyiTypeBoundary()

            alignmentSection
                .hoyiTypeBoundary()

            secondaryActionsRow(videoURL: videoURL)
                .hoyiTypeBoundary()

            Text(strings.bi(
                "收藏可在 30 天历史期内免受滚动缓存自动清理；如需永久留存，请导出到相册。",
                "Pinning protects this clip from rolling cache eviction during the 30-day history window; export to Photos for permanent keeping."
            ))
            .hoyiTypography(.navBottomLabel)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var effectiveDisplayAspectRatio: CGFloat {
        let baseSize: CGSize
        if let natural = controller.naturalDisplaySize, natural.width > 0, natural.height > 0 {
            baseSize = natural
        } else if record.width > 0 && record.height > 0 {
            baseSize = CGSize(width: record.width, height: record.height)
        } else {
            return 16.0 / 9.0
        }
        let rot = ShotMediaRecord.normalizedDisplayRotationDegrees(record.displayRotationDegrees)
        let displayW = (rot == 90 || rot == 270) ? baseSize.height : baseSize.width
        let displayH = (rot == 90 || rot == 270) ? baseSize.width : baseSize.height
        return max(0.35, min(3.0, displayW / max(1, displayH)))
    }

    private var videoViewport: some View {
        let isPortraitDisplay = effectiveDisplayAspectRatio < 0.9
        let viewportHeight: CGFloat = isPortraitDisplay
            ? (compactLandscape ? 216 : 320)
            : (compactLandscape ? 176 : 244)
        return ZStack {
            ShotVideoPlayerLayerView(
                player: controller.player,
                rotationDegrees: record.displayRotationDegrees
            )
            .frame(maxWidth: .infinity)
            .frame(height: viewportHeight)
            .background(Color.black)

            if !controller.isPlaying {
                Circle()
                    .fill(Color.black.opacity(0.46))
                    .frame(width: 54, height: 54)
                    .overlay(
                        Image(systemName: "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .offset(x: 1.5)
                    )
                    .allowsHitTesting(false)
            }

            VStack {
                HStack {
                    if record.calibrationState == .calibrated {
                        Text(verbatim: Self.formatSignedSecondsLabel(
                            prefix: strings.bi("曲线", "Shot"),
                            ms: syncedShotElapsedMs
                        ))
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.58)))
                    }
                    Spacer()
                    Text(verbatim: "\(Self.formatClock(controller.currentVideoTimeMs)) / \(Self.formatClock(effectiveDurationMs))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.58)))
                }
                .padding(8)
                Spacer()

                if let caption = activeDiagnosisMoment {
                    videoDiagnosisCaptionPill(for: caption)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 8)
                }
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            hapticSelectionTick &+= 1
            controller.togglePlayPause()
        }
    }

    private func videoDiagnosisCaptionPill(for moment: ShotReviewVideoMoment) -> some View {
        let dotColor: Color = {
            switch moment.tone {
            case .deviation: return theme.alarm
            case .highlight: return theme.success
            case .neutral: return Color.white.opacity(0.8)
            }
        }()
        let timeLabel = ShotVideoMomentFormatting.secondsLabel(moment.shotElapsedMs)
        let captionText: String
        if moment.excerpt.isEmpty || moment.excerpt == moment.title {
            captionText = "\(timeLabel) · \(moment.title)"
        } else {
            captionText = "\(timeLabel) · \(moment.title) — \(moment.excerpt)"
        }

        return HStack(alignment: .center, spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
            Text(captionText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.black.opacity(0.72))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(dotColor.opacity(0.45), lineWidth: 0.75)
        )
        .accessibilityIdentifier("history_video_moment_caption_pill")
    }

    private var transportBar: some View {
        HStack(spacing: 8) {
            Button {
                hapticSelectionTick &+= 1
                controller.togglePlayPause()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                    Text(controller.isPlaying ? strings.bi("暂停", "Pause") : strings.bi("播放", "Play"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                }
                .padding(.horizontal, 14)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
            .accessibilityIdentifier("history_video_play_pause_button")

            VStack(alignment: .leading, spacing: 2) {
                Text(strings.bi("拖动下方曲线可实时定位画面", "Scrub curve below to seek video"))
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(verbatim: "\(Self.formatDurationSeconds(controller.currentVideoTimeMs)) / \(Self.formatDurationSeconds(effectiveDurationMs))")
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .foregroundStyle(theme.ink)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await rotateDisplayQuarterTurn() }
            } label: {
                Image(systemName: "rotate.right")
                    .font(.system(size: 14, weight: .semibold))
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                record.displayRotationDegrees != 0
                    ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                    : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
            )
            .disabled(isWorking)
            .accessibilityLabel(
                strings.bi(
                    "顺时针旋转画面 90°（当前 \(record.displayRotationDegrees)°）",
                    "Rotate video 90° clockwise (current \(record.displayRotationDegrees)°)"
                )
            )
            .accessibilityIdentifier("history_video_rotate_button")

            Button {
                hapticSelectionTick &+= 1
                controller.toggleSpeed()
            } label: {
                Text(verbatim: controller.isHalfSpeed ? "0.5×" : "1×")
                    .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                    .padding(.horizontal, 14)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                controller.isHalfSpeed
                    ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius))
                    : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
            )
            .accessibilityLabel(
                controller.isHalfSpeed
                    ? strings.bi("当前 0.5 倍慢放，点击切换 1 倍速", "Playback speed 0.5x, tap for 1x")
                    : strings.bi("当前 1 倍速，点击切换 0.5 倍慢放", "Playback speed 1x, tap for 0.5x")
            )
            .accessibilityIdentifier("history_video_speed_toggle")
        }
    }

    private var alignmentSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if record.calibrationState == .uncalibrated {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "clock.badge.exclamationmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(theme.preheatAmber)
                        .padding(.top, 2)
                    Text(strings.bi(
                        "该片段尚未自动校准曲线时间轴，可用下方 ±0.5s 微调后点击「确认对齐」。",
                        "This clip's timeline was not auto-calibrated. Nudge ±0.5s below and tap Confirm Sync to align."
                    ))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
            }

            HStack(spacing: 6) {
                Button {
                    Task { await performSmartAutoAlign() }
                } label: {
                    HStack(spacing: 5) {
                        if isAutoAligning {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "wand.and.stars")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(
                            isAutoAligning
                                ? strings.bi("对齐中…", "Aligning…")
                                : strings.bi("智能对齐", "Auto-Align")
                        )
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.76)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWorking || isAutoAligning || samples.isEmpty)
                .accessibilityIdentifier("history_video_auto_align_button")

                Button {
                    hapticSelectionTick &+= 1
                    controller.pause()
                    showAlignmentStudio = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.below.rectangle")
                            .font(.system(size: 13, weight: .semibold))
                        Text(strings.bi("同屏校准", "Align Studio"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.76)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWorking || isAutoAligning || videoURL == nil)
                .accessibilityIdentifier("history_video_open_calibrator_button")

                if let onOpenKeyframeLightbox {
                    Button {
                        hapticSelectionTick &+= 1
                        controller.pause()
                        onOpenKeyframeLightbox()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "square.grid.3x3")
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(strings.bi("3×3 关键帧", "3×3 Sheet"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.74)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    .disabled(isWorking || isAutoAligning)
                    .accessibilityIdentifier("history_video_keyframe_lightbox_button")
                }
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(strings.bi("时间微调", "Sync Offset"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    Text(verbatim: Self.formatOffsetSeconds(record.manualOffsetAdjustMs))
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .foregroundStyle(theme.ink)
                }
                .frame(minWidth: 56, alignment: .leading)

                Button {
                    Task { await nudgeManualOffset(deltaMs: -500) }
                } label: {
                    Text(verbatim: "-0.5s")
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .frame(minWidth: 52)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWorking || isAutoAligning)
                .accessibilityIdentifier("history_video_offset_minus")

                Button {
                    Task { await nudgeManualOffset(deltaMs: 500) }
                } label: {
                    Text(verbatim: "+0.5s")
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .frame(minWidth: 52)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isWorking || isAutoAligning)
                .accessibilityIdentifier("history_video_offset_plus")

                Spacer(minLength: 4)

                Button {
                    Task { await confirmAlignment() }
                } label: {
                    Text(
                        record.calibrationState == .calibrated
                            ? strings.bi("已对齐", "Synced")
                            : strings.bi("确认对齐", "Confirm Sync")
                    )
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(
                    record.calibrationState == .uncalibrated
                        ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                        : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
                )
                .disabled(isWorking || isAutoAligning)
                .accessibilityIdentifier("history_video_offset_confirm")
            }
        }
        .padding(10)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func secondaryActionsRow(videoURL: URL) -> some View {
        HStack(spacing: 8) {
            Button {
                Task { await togglePinned() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: record.pinned ? "pin.fill" : "pin")
                        .font(.system(size: 13, weight: .semibold))
                    Text(record.pinned ? strings.bi("已收藏", "Pinned") : strings.bi("收藏保留", "Pin"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(
                record.pinned
                    ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                    : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
            )
            .disabled(isWorking)
            .accessibilityIdentifier("history_video_pin_button")

            Button {
                Task { await exportVideoToPhotos(videoURL: videoURL) }
            } label: {
                HStack(spacing: 5) {
                    if isExportingToPhotos {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    Text(strings.bi("存相册", "Save"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(isExportingToPhotos || isWorking)
            .accessibilityIdentifier("history_video_export_button")

            Button(role: .destructive) {
                hapticSelectionTick &+= 1
                confirmDeleteVideo = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                    Text(strings.bi("删录像", "Delete"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
            .disabled(isWorking)
            .accessibilityIdentifier("history_video_delete_button")
        }
    }

    // MARK: - Pending / Failed Transfer Card

    private var pendingOrFailedBody: some View {
        let isTransferring = isRetryingDownload || (store.shotCaptureCoordinator?.isTransferring == true)
        let progress = store.shotCaptureCoordinator?.transferProgress

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: record.transferState == .pendingDownload ? "wifi.exclamationmark" : "exclamationmark.triangle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.preheatAmber)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        record.transferState == .pendingDownload
                            ? strings.bi(
                                "本杯录像尚在无线镜头端待回传，连接同一 Wi-Fi 后可一键补拉。",
                                "This shot's video is still waiting on the wireless camera. Connect on the same Wi-Fi and tap below to download."
                            )
                            : strings.bi(
                                "上次拉取录像未完成，可重新尝试拉取或移除该占位记录。",
                                "The previous video transfer did not complete. Retry downloading or discard this pending clip."
                            )
                    )
                    .hoyiTypography(.caption, weightOverride: 500)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                    if let lastError = record.lastError, !lastError.isEmpty {
                        Text(lastError)
                            .hoyiTypography(.navBottomLabel)
                            .foregroundStyle(theme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)

            if isTransferring, let progress {
                ProgressView(value: progress)
                    .tint(theme.pressure)
            }

            HStack(spacing: 8) {
                Button {
                    Task { await retryPendingDownload() }
                } label: {
                    HStack(spacing: 6) {
                        if isTransferring {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(strings.bi("重新拉取录像", "Retry Video Download"))
                            .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .disabled(isTransferring)
                .accessibilityIdentifier("history_video_retry_download_button")

                Button(role: .destructive) {
                    hapticSelectionTick &+= 1
                    confirmDeleteVideo = true
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .disabled(isTransferring)
                .accessibilityLabel(strings.bi("删除待拉取录像记录", "Delete Pending Clip"))
                .accessibilityIdentifier("history_video_delete_button")
            }
        }
    }

    private func feedbackBanner(_ text: String, isError: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isError ? theme.preheatAmber : theme.success)
                .padding(.top, 2)
            Text(text)
                .hoyiTypography(.caption, weightOverride: 500)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                feedbackMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(theme.muted)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiChrome())
            .accessibilityLabel(strings.bi("关闭提示", "Dismiss Notice"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(isError ? .semanticWarning : .card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    // MARK: - Actions

    private func applyExternalSeek(_ command: ShotVideoSeekCommand) {
        let latestOffset = store.mediaRecord(forShotId: shotId)?.effectiveVideoStartOffsetMs
            ?? record.effectiveVideoStartOffsetMs
        let targetVideoMs = max(Int64(0), command.shotElapsedMs - latestOffset)
        controller.seekAndPlay(videoTimeMs: targetVideoMs, playbackRate: command.playbackRate)
    }

    private func performSmartAutoAlign() async {
        guard !isAutoAligning, !isWorking else { return }
        isAutoAligning = true
        defer { isAutoAligning = false }
        controller.pause()
        hapticSelectionTick &+= 1

        guard let estimate = await store.estimateShotVideoAutoAlignment(
            forShotId: shotId,
            samples: samples,
            shotDurationMs: shotDurationMs
        ) else {
            feedbackMessage = strings.bi(
                "当前曲线或视频帧不足，请点「同屏校准」手动对准首滴。",
                "Not enough telemetry or frames. Open Align Studio to snap to first drip."
            )
            feedbackIsError = true
            return
        }

        let pct = Int((estimate.correlation * 100.0).rounded())
        guard estimate.isApplicableByUserAction else {
            if estimate.confidence == .insufficientSignal {
                feedbackMessage = strings.bi(
                    "有效液柱动态变化较弱，未自动修改；请点「同屏校准」用「此帧=首滴 / 停泵」一键对齐。",
                    "Weak stream contrast detected; offset left unchanged. Open Align Studio to snap to First Drip or Stop."
                )
            } else if estimate.shakeFraction > 0.78 && estimate.correlation < 0.05 {
                feedbackMessage = strings.bi(
                    "检测到整幅画面剧烈晃动，未自动修改；请点「同屏校准」对准首滴或停泵。",
                    "Strong whole-frame camera shake detected; offset left unchanged. Open Align Studio to snap to First Drip."
                )
            } else {
                feedbackMessage = strings.bi(
                    "远距或反光导致边缘匹配度偏低（\(pct)%），未改动；请点「同屏校准」轻点粉碗框选液柱，或直接对准首滴/停泵。",
                    "Low edge match (\(pct)%) due to distance or reflections; offset unchanged. Open Align Studio to pin the stream or snap to First Drip."
                )
            }
            feedbackIsError = true
            return
        }

        do {
            let updated = try await store.updateShotMediaManualOffset(
                adjustMs: estimate.suggestedDeltaMs,
                markCalibrated: true,
                alignmentMethod: .visualAuto,
                autoAlignConfidence: estimate.correlation,
                forShotId: shotId
            )
            hapticSuccessTick &+= 1
            onPlaybackElapsedMsChanged(controller.currentVideoTimeMs + updated.effectiveVideoStartOffsetMs)
            feedbackMessage = strings.bi(
                "已智能对齐（调整 \(Self.formatOffsetSeconds(updated.manualOffsetAdjustMs))，匹配度 \(pct)%），可点「同屏校准」复核。",
                "Auto-aligned (\(Self.formatOffsetSeconds(updated.manualOffsetAdjustMs)), \(pct)% match). Open Align Studio to inspect."
            )
            feedbackIsError = false
        } catch {
            feedbackMessage = strings.bi("保存智能对齐失败，请重试。", "Could not save auto-alignment. Please try again.")
            feedbackIsError = true
        }
    }

    private func nudgeManualOffset(deltaMs: Int64) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        hapticSelectionTick &+= 1

        let nextAdjustMs = record.manualOffsetAdjustMs + deltaMs
        do {
            let updated = try await store.updateShotMediaManualOffset(
                adjustMs: nextAdjustMs,
                markCalibrated: false,
                alignmentMethod: .manual,
                autoAlignConfidence: nil,
                forShotId: shotId
            )
            onPlaybackElapsedMsChanged(controller.currentVideoTimeMs + updated.effectiveVideoStartOffsetMs)
            feedbackMessage = nil
            feedbackIsError = false
        } catch {
            feedbackMessage = strings.bi(
                "更新时间偏移失败，请重试。",
                "Could not update timeline offset. Please try again."
            )
            feedbackIsError = true
        }
    }

    private func confirmAlignment() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        hapticSuccessTick &+= 1

        do {
            let updated = try await store.updateShotMediaManualOffset(
                adjustMs: record.manualOffsetAdjustMs,
                markCalibrated: true,
                forShotId: shotId
            )
            onPlaybackElapsedMsChanged(controller.currentVideoTimeMs + updated.effectiveVideoStartOffsetMs)
            feedbackMessage = strings.bi(
                "已保存时间轴对齐，后续 AI 复盘将按校准后时刻抽取关键帧。",
                "Timeline alignment saved. Future AI reviews will use calibrated keyframes."
            )
            feedbackIsError = false
        } catch {
            feedbackMessage = strings.bi(
                "保存对齐失败，请重试。",
                "Could not save alignment. Please try again."
            )
            feedbackIsError = true
        }
    }

    private func togglePinned() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        hapticSelectionTick &+= 1

        let targetPinned = !record.pinned
        do {
            _ = try await store.setShotMediaPinned(targetPinned, forShotId: shotId)
            hapticSuccessTick &+= 1
            feedbackMessage = targetPinned
                ? strings.bi(
                    "已收藏本段录像（30 天历史期内免受滚动清理）。",
                    "Clip pinned (protected from rolling cache eviction during the 30-day history window)."
                )
                : strings.bi("已取消收藏。", "Clip unpinned.")
            feedbackIsError = false
        } catch ShotMediaStoreError.pinBudgetExceeded {
            feedbackMessage = strings.bi(
                "已收藏录像空间达到配额上限，请先取消部分旧收藏、调大缓存配额或导出到相册。",
                "Pinned clips reached your storage quota. Unpin older clips, raise the quota in Camera settings, or export to Photos."
            )
            feedbackIsError = true
        } catch {
            feedbackMessage = strings.bi(
                "更新收藏状态失败，请重试。",
                "Could not update pin state. Please try again."
            )
            feedbackIsError = true
        }
    }

    private func rotateDisplayQuarterTurn() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        hapticSelectionTick &+= 1

        let nextDegrees = (record.displayRotationDegrees + 90) % 360
        do {
            _ = try await store.updateShotMediaDisplayRotation(
                degrees: nextDegrees,
                forShotId: shotId
            )
            feedbackMessage = nil
            feedbackIsError = false
        } catch {
            feedbackMessage = strings.bi(
                "保存画面旋转失败，请重试。",
                "Could not save video rotation. Please try again."
            )
            feedbackIsError = true
        }
    }

    private func exportVideoToPhotos(videoURL: URL) async {
        guard !isExportingToPhotos else { return }
        isExportingToPhotos = true
        defer { isExportingToPhotos = false }
        hapticSelectionTick &+= 1

        do {
            try await ShotVideoPhotoLibraryExporter.saveVideo(
                at: videoURL,
                rotationDegrees: record.displayRotationDegrees
            )
            hapticSuccessTick &+= 1
            feedbackMessage = strings.bi(
                "录像已保存到系统相册，可永久留存。",
                "Video saved to Photos for permanent keeping."
            )
            feedbackIsError = false
        } catch ShotVideoPhotoLibraryExporter.ExportError.denied,
                ShotVideoPhotoLibraryExporter.ExportError.restricted {
            feedbackMessage = strings.bi(
                "未获得相册写入权限，请在系统设置中允许 OpenHOYI 添加照片与视频。",
                "Photo Library write access is denied. Allow Add Photos Only for OpenHOYI in Settings."
            )
            feedbackIsError = true
        } catch ShotVideoPhotoLibraryExporter.ExportError.notDetermined {
            feedbackMessage = strings.bi("尚未确认相册权限，请重试。", "Photo Library permission was not granted yet.")
            feedbackIsError = true
        } catch {
            feedbackMessage = strings.bi(
                "保存到相册失败：\(error.localizedDescription)",
                "Could not save video to Photos: \(error.localizedDescription)"
            )
            feedbackIsError = true
        }
    }

    private func performDeleteVideoOnly() async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        controller.teardown()
        onPlaybackElapsedMsChanged(nil)
        await store.deleteShotMedia(forShotId: shotId)
        hapticSuccessTick &+= 1
    }

    private func retryPendingDownload() async {
        guard !isRetryingDownload else { return }
        isRetryingDownload = true
        defer { isRetryingDownload = false }
        hapticSelectionTick &+= 1

        let ok = await store.retryPendingShotVideoDownload(forShotId: shotId)
        if ok {
            hapticSuccessTick &+= 1
            feedbackMessage = strings.bi("录像已补拉完成。", "Video downloaded successfully.")
            feedbackIsError = false
        } else {
            feedbackMessage = store.shotCaptureCoordinator?.lastErrorNotice ?? strings.bi(
                "未能拉取录像，请确认无线镜头在线且处于同一局域网后重试。",
                "Could not download video. Make sure the wireless camera is online on the same Wi-Fi and retry."
            )
            feedbackIsError = true
        }
    }

    // MARK: - Formatting Helpers

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func formatDurationSeconds(_ ms: Int64) -> String {
        let clamped = max(0, ms)
        return String(format: "%.1fs", locale: posixLocale, Double(clamped) / 1_000.0)
    }

    private static func formatClock(_ ms: Int64) -> String {
        let clampedSec = max(0, Int((Double(max(0, ms)) / 1_000.0).rounded(.down)))
        let mins = clampedSec / 60
        let secs = clampedSec % 60
        return String(format: "%02d:%02d", locale: posixLocale, mins, secs)
    }

    private static func formatOffsetSeconds(_ ms: Int64) -> String {
        let sec = Double(ms) / 1_000.0
        if ms > 0 {
            return String(format: "+%.1fs", locale: posixLocale, sec)
        }
        return String(format: "%.1fs", locale: posixLocale, sec)
    }

    private static func formatSignedSecondsLabel(prefix: String, ms: Int64) -> String {
        let sec = Double(ms) / 1_000.0
        return "\(prefix) \(String(format: "%.1fs", locale: posixLocale, sec))"
    }
}

// MARK: - Calibrated Video Timeline with Clickable AI / Physics Moment Pins

private struct ShotVideoMomentTimelineBar: View {
    let moments: [ShotReviewVideoMoment]
    let currentVideoTimeMs: Int64
    let durationMs: Int64
    let activeMomentId: String?
    let photoWallpaper: Bool
    let onSeekVideoTimeMs: (Int64) -> Void
    let onSelectMoment: (ShotReviewVideoMoment) -> Void

    @Environment(\.hoyiTheme) private var theme

    private var safeDurationMs: Int64 {
        max(1, durationMs)
    }

    private func pinColor(for tone: ShotReviewMomentTone) -> Color {
        switch tone {
        case .deviation: return theme.alarm
        case .highlight: return theme.success
        case .neutral: return theme.muted
        }
    }

    var body: some View {
        let clampedProgress = max(0.0, min(1.0, Double(currentVideoTimeMs) / Double(safeDurationMs)))

        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let trackY: CGFloat = 14

                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.surface)
                        .frame(height: 5)
                        .position(x: width * 0.5, y: trackY)

                    Capsule(style: .continuous)
                        .fill(theme.pressure.opacity(0.82))
                        .frame(width: max(5, width * clampedProgress), height: 5)
                        .position(x: max(2.5, width * clampedProgress * 0.5), y: trackY)

                    ForEach(moments) { moment in
                        let frac = max(0.0, min(1.0, Double(moment.videoTimeMs) / Double(safeDurationMs)))
                        let isActive = (moment.id == activeMomentId)
                        let color = pinColor(for: moment.tone)
                        let xPos = max(7, min(width - 7, width * frac))

                        Button {
                            onSelectMoment(moment)
                        } label: {
                            Circle()
                                .fill(color)
                                .frame(width: isActive ? 12 : 9, height: isActive ? 12 : 9)
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: isActive ? 2 : 1.25)
                                )
                                .frame(width: 28, height: 28)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .position(x: xPos, y: trackY)
                        .accessibilityLabel(
                            "\(ShotVideoMomentFormatting.secondsLabel(moment.shotElapsedMs)) \(moment.title)"
                        )
                        .accessibilityIdentifier("history_video_timeline_pin_\(moment.id)")
                    }

                    Circle()
                        .fill(theme.ink)
                        .frame(width: 8, height: 8)
                        .overlay(Circle().strokeBorder(theme.surface, lineWidth: 1.5))
                        .position(x: max(4, min(width - 4, width * clampedProgress)), y: trackY)
                        .allowsHitTesting(false)
                }
                .frame(height: 28)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    let frac = max(0.0, min(1.0, Double(location.x / width)))
                    let targetMs = Int64((Double(safeDurationMs) * frac).rounded())
                    onSeekVideoTimeMs(targetMs)
                }
            }
            .frame(height: 28)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(moments) { moment in
                        let isActive = (moment.id == activeMomentId)
                        let color = pinColor(for: moment.tone)
                        Button {
                            onSelectMoment(moment)
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 6, height: 6)
                                Text(verbatim: ShotVideoMomentFormatting.secondsLabel(moment.shotElapsedMs))
                                    .hoyiNumericReadout(.navBottomLabel, weightOverride: 700, rounded: false)
                                    .foregroundStyle(isActive ? color : theme.ink)
                                Text(moment.title)
                                    .hoyiTypography(.navBottomLabel, weightOverride: isActive ? 700 : 500, singleLine: true)
                                    .foregroundStyle(isActive ? theme.ink : theme.muted)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(minHeight: 32)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isActive ? color.opacity(theme.isDark ? 0.24 : 0.14) : theme.surface)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(
                                        isActive ? color.opacity(0.65) : theme.cardBorderStroke,
                                        lineWidth: isActive ? 1.0 : 0.75
                                    )
                            )
                        }
                        .buttonStyle(.hoyiChrome(scaleOnPress: true))
                        .accessibilityIdentifier("history_video_moment_chip_\(moment.id)")
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiTypeBoundary()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history_video_moment_timeline_bar")
    }
}

// MARK: - MainActor AVPlayer Controller (~30 Hz Observer + Throttled 100ms Seek)

@MainActor
@Observable
final class ShotVideoPlaybackController {
    private final class ObserverCleanupBox: @unchecked Sendable {
        private let lock = NSLock()
        private let player: AVPlayer
        private var timeToken: Any?
        private var endToken: NSObjectProtocol?

        init(player: AVPlayer) {
            self.player = player
        }

        func store(timeToken: Any?, endToken: NSObjectProtocol?) {
            let old: (Any?, NSObjectProtocol?) = lock.withLock {
                let prev = (self.timeToken, self.endToken)
                self.timeToken = timeToken
                self.endToken = endToken
                return prev
            }
            cleanup(timeToken: old.0, endToken: old.1)
        }

        func clear() {
            store(timeToken: nil, endToken: nil)
        }

        private func cleanup(timeToken: Any?, endToken: NSObjectProtocol?) {
            if let token = timeToken {
                if Thread.isMainThread {
                    player.removeTimeObserver(token)
                } else {
                    let playerRef = player
                    nonisolated(unsafe) let tokenRef = token
                    DispatchQueue.main.async {
                        playerRef.removeTimeObserver(tokenRef)
                    }
                }
            }
            if let end = endToken {
                NotificationCenter.default.removeObserver(end)
            }
        }

        deinit {
            clear()
        }
    }

    let player: AVPlayer

    private(set) var isPlaying: Bool = false
    private(set) var playbackRate: Float = 1.0
    private(set) var currentVideoTimeMs: Int64 = 0
    private(set) var durationMs: Int64 = 0
    private(set) var naturalDisplaySize: CGSize? = nil

    var isHalfSpeed: Bool { playbackRate < 0.75 }
    var isLoaded: Bool { loadedURL != nil }

    @ObservationIgnored var onPlaybackVideoTimeMs: ((Int64) -> Void)?
    @ObservationIgnored private let observerBox: ObserverCleanupBox
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var isSeekInFlight: Bool = false
    @ObservationIgnored private var pendingSeekTargetMs: Int64?
    @ObservationIgnored private var lastSeekIssuedAt: Date = .distantPast
    @ObservationIgnored private var seekThrottleTask: Task<Void, Never>?
    @ObservationIgnored private var seekAndPlayGeneration: UInt64 = 0

    private static let minSeekIntervalSeconds: TimeInterval = 0.04
    private static let seekTolerance = CMTime(value: 100, timescale: 1_000)

    init() {
        let avPlayer = AVPlayer()
        avPlayer.isMuted = true
        avPlayer.actionAtItemEnd = .pause
        avPlayer.preventsDisplaySleepDuringVideoPlayback = false
        self.player = avPlayer
        self.observerBox = ObserverCleanupBox(player: avPlayer)
    }

    func load(url: URL, fallbackDurationMs: Int64) async {
        cancelPendingSeeks()
        player.pause()
        isPlaying = false
        loadedURL = url
        currentVideoTimeMs = 0
        durationMs = max(0, fallbackDurationMs)
        naturalDisplaySize = nil

        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        installObservers(for: item)

        if let loadedDuration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(loadedDuration)
            if seconds.isFinite && seconds > 0 && loadedURL == url {
                durationMs = max(durationMs, Int64((seconds * 1_000.0).rounded()))
            }
        }
        if let tracks = try? await asset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let natural = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform),
           loadedURL == url {
            let oriented = natural.applying(transform)
            let w = abs(oriented.width)
            let h = abs(oriented.height)
            if w > 0 && h > 0 {
                naturalDisplaySize = CGSize(width: w, height: h)
            }
        }
    }

    func togglePlayPause() {
        guard loadedURL != nil else { return }
        if isPlaying {
            pause()
        } else {
            cancelPendingSeeks()
            seekAndPlayGeneration &+= 1
            let expectedGen = seekAndPlayGeneration
            let nearEnd = durationMs > 200 && currentVideoTimeMs >= (durationMs - 120)
            if nearEnd {
                currentVideoTimeMs = 0
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.loadedURL != nil,
                              self.seekAndPlayGeneration == expectedGen else { return }
                        self.startPlaybackAtCurrentRate()
                    }
                }
            } else {
                startPlaybackAtCurrentRate()
            }
        }
    }

    func pause() {
        seekAndPlayGeneration &+= 1
        player.pause()
        isPlaying = false
    }

    func toggleSpeed() {
        playbackRate = isHalfSpeed ? 1.0 : 0.5
        if isPlaying {
            player.rate = playbackRate
        }
    }

    func seekFromExternalScrub(videoTimeMs: Int64) {
        guard loadedURL != nil else { return }
        seekAndPlayGeneration &+= 1
        if isPlaying {
            pause()
        }
        let upper = max(durationMs, videoTimeMs)
        let clamped = max(Int64(0), min(upper, videoTimeMs))
        currentVideoTimeMs = clamped
        pendingSeekTargetMs = clamped
        scheduleNextPendingSeek()
    }

    func seekPrecise(videoTimeMs: Int64) {
        guard loadedURL != nil else { return }
        seekAndPlayGeneration &+= 1
        if isPlaying {
            pause()
        }
        cancelPendingSeeks()
        let upper = max(durationMs, videoTimeMs)
        let clamped = max(Int64(0), min(upper, videoTimeMs))
        currentVideoTimeMs = clamped
        onPlaybackVideoTimeMs?(clamped)
        let cmTime = CMTime(value: clamped, timescale: 1_000)
        let tol = CMTime(value: 30, timescale: 1_000)
        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol)
    }

    func seekAndPlay(videoTimeMs: Int64, playbackRate targetRate: Float) {
        guard loadedURL != nil else { return }
        cancelPendingSeeks()
        seekAndPlayGeneration &+= 1
        let expectedGen = seekAndPlayGeneration
        playbackRate = max(0.25, min(2.0, targetRate))
        let upper = max(durationMs, videoTimeMs)
        let clamped = max(Int64(0), min(upper, videoTimeMs))
        currentVideoTimeMs = clamped
        onPlaybackVideoTimeMs?(clamped)
        let cmTime = CMTime(value: clamped, timescale: 1_000)
        let tol = CMTime(value: 30, timescale: 1_000)
        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.loadedURL != nil,
                      self.seekAndPlayGeneration == expectedGen else { return }
                self.startPlaybackAtCurrentRate()
            }
        }
    }

    func teardown() {
        seekAndPlayGeneration &+= 1
        cancelPendingSeeks()
        player.pause()
        isPlaying = false
        loadedURL = nil
        observerBox.clear()
        player.replaceCurrentItem(with: nil)
    }

    // MARK: - Private

    private func startPlaybackAtCurrentRate() {
        isPlaying = true
        player.playImmediately(atRate: playbackRate)
        onPlaybackVideoTimeMs?(currentVideoTimeMs)
    }

    private func installObservers(for item: AVPlayerItem) {
        let interval = CMTime(value: 1, timescale: 30) // ~30 Hz
        let timeToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            MainActor.assumeIsolated {
                self?.handlePeriodicTime(cmTime)
            }
        }
        let endToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.isPlaying = false
                if self.durationMs > 0 {
                    self.currentVideoTimeMs = self.durationMs
                    self.onPlaybackVideoTimeMs?(self.durationMs)
                }
            }
        }
        observerBox.store(timeToken: timeToken, endToken: endToken)
    }

    private func handlePeriodicTime(_ cmTime: CMTime) {
        guard isPlaying else { return }
        let seconds = CMTimeGetSeconds(cmTime)
        guard seconds.isFinite, seconds >= 0 else { return }
        let ms = Int64((seconds * 1_000.0).rounded())
        currentVideoTimeMs = ms
        onPlaybackVideoTimeMs?(ms)
    }

    private func scheduleNextPendingSeek() {
        guard !isSeekInFlight, pendingSeekTargetMs != nil else { return }
        let elapsed = Date().timeIntervalSince(lastSeekIssuedAt)
        if elapsed >= Self.minSeekIntervalSeconds {
            flushPendingSeek()
        } else if seekThrottleTask == nil {
            let remaining = max(0.005, Self.minSeekIntervalSeconds - elapsed)
            seekThrottleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                guard let self, !Task.isCancelled else { return }
                self.seekThrottleTask = nil
                self.flushPendingSeek()
            }
        }
    }

    private func flushPendingSeek() {
        guard !isSeekInFlight, let targetMs = pendingSeekTargetMs else { return }
        pendingSeekTargetMs = nil
        isSeekInFlight = true
        lastSeekIssuedAt = Date()

        let cmTime = CMTime(value: targetMs, timescale: 1_000)
        player.seek(to: cmTime, toleranceBefore: Self.seekTolerance, toleranceAfter: Self.seekTolerance) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeekInFlight = false
                if self.pendingSeekTargetMs != nil {
                    self.scheduleNextPendingSeek()
                }
            }
        }
    }

    private func cancelPendingSeeks() {
        seekThrottleTask?.cancel()
        seekThrottleTask = nil
        pendingSeekTargetMs = nil
        isSeekInFlight = false
    }
}

// MARK: - Lightweight UIKit AVPlayerLayer Surface

#if canImport(UIKit)
struct ShotVideoPlayerLayerView: UIViewRepresentable {
    let player: AVPlayer
    let rotationDegrees: Int

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        view.rotationDegrees = rotationDegrees
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.rotationDegrees != rotationDegrees {
            uiView.rotationDegrees = rotationDegrees
        }
    }

    final class PlayerContainerView: UIView {
        let playerLayer = AVPlayerLayer()
        var rotationDegrees: Int = 0 {
            didSet {
                if oldValue != rotationDegrees {
                    setNeedsLayout()
                }
            }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            playerLayer.videoGravity = .resizeAspect
            layer.addSublayer(playerLayer)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let normalized = ShotMediaRecord.normalizedDisplayRotationDegrees(rotationDegrees)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let swapAxes = (normalized == 90 || normalized == 270)
            let targetBounds = swapAxes
                ? CGRect(x: 0, y: 0, width: bounds.height, height: bounds.width)
                : bounds
            playerLayer.transform = CATransform3DIdentity
            playerLayer.bounds = targetBounds
            playerLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
            if normalized != 0 {
                let radians = CGFloat(normalized) * .pi / 180.0
                playerLayer.transform = CATransform3DMakeRotation(radians, 0, 0, 1)
            }
            CATransaction.commit()
        }
    }
}
#else
struct ShotVideoPlayerLayerView: View {
    let player: AVPlayer
    let rotationDegrees: Int

    var body: some View {
        Color.black
    }
}
#endif

// MARK: - Photos Library Video Exporter (`NSPhotoLibraryAddUsageDescription`)

private enum ShotVideoPhotoLibraryExporter {
    enum ExportError: Error {
        case denied
        case restricted
        case notDetermined
        case failed(String)
    }

    static func saveVideo(at fileURL: URL, rotationDegrees: Int = 0) async throws {
        let normalizedRotation = ShotMediaRecord.normalizedDisplayRotationDegrees(rotationDegrees)
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch status {
        case .authorized, .limited:
            var tempExportURL: URL?
            defer {
                if let tempExportURL {
                    try? FileManager.default.removeItem(at: tempExportURL)
                }
            }
            let targetURL: URL
            if normalizedRotation != 0 {
                let rotatedURL = try await exportLosslesslyRotatedCopy(
                    from: fileURL,
                    additionalClockwiseDegrees: normalizedRotation
                )
                tempExportURL = rotatedURL
                targetURL = rotatedURL
            } else {
                targetURL = fileURL
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: targetURL)
                }
            } catch {
                throw ExportError.failed(error.localizedDescription)
            }
        case .denied:
            throw ExportError.denied
        case .restricted:
            throw ExportError.restricted
        case .notDetermined:
            throw ExportError.notDetermined
        @unknown default:
            throw ExportError.denied
        }
    }

    private static func exportLosslesslyRotatedCopy(
        from sourceURL: URL,
        additionalClockwiseDegrees degrees: Int
    ) async throws -> URL {
        let asset = AVURLAsset(url: sourceURL)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let sourceTrack = tracks.first else {
            throw ExportError.failed("No video track found.")
        }
        let naturalSize = try await sourceTrack.load(.naturalSize)
        let existingTransform = try await sourceTrack.load(.preferredTransform)

        let composition = AVMutableComposition()
        guard let compTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw ExportError.failed("Unable to create video composition track.")
        }
        try compTrack.insertTimeRange(
            CMTimeRange(start: .zero, duration: duration),
            of: sourceTrack,
            at: .zero
        )

        let rect0 = CGRect(origin: .zero, size: naturalSize).applying(existingTransform)
        let normalizedExisting = existingTransform.concatenating(
            CGAffineTransform(translationX: -rect0.minX, y: -rect0.minY)
        )
        let rotated = normalizedExisting.concatenating(
            CGAffineTransform(rotationAngle: CGFloat(degrees) * .pi / 180.0)
        )
        let rect1 = CGRect(origin: .zero, size: naturalSize).applying(rotated)
        compTrack.preferredTransform = rotated.concatenating(
            CGAffineTransform(translationX: -rect1.minX, y: -rect1.minY)
        )

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("openhoyi-rot-\(UUID().uuidString.lowercased()).mp4")
        try? FileManager.default.removeItem(at: outURL)

        guard let session = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw ExportError.failed("Unable to initialize video export session.")
        }
        session.shouldOptimizeForNetworkUse = true
        if #available(iOS 18.0, *) {
            try await session.export(to: outURL, as: .mp4)
        } else {
            session.outputURL = outURL
            session.outputFileType = .mp4
            await session.export()
            guard session.status == .completed else {
                throw ExportError.failed(session.error?.localizedDescription ?? "Video export did not complete.")
            }
        }
        return outURL
    }
}
