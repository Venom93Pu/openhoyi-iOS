@preconcurrency import AVFoundation
import Foundation
import HoyiData
import HoyiPresentation
import SwiftUI

/// Zero-scroll single-screen Video + Synchronized Mini Curve alignment studio.
///
/// Layout guarantees:
/// - Wide landscape (`width >= 600 && width > height`, covering iPad landscape & iPhone landscape):
///   side-by-side video (left) + synchronized mini curve & calibration controls (right).
/// - Portrait / compact: tight single-screen vertical stack placing the synchronized mini curve
///   directly underneath the video viewport (zero vertical scrolling required).
/// - Uses `HorizontalChartScrubOverlay` (UIKit pan gesture) for smooth curve scrubbing,
///   `.interactiveDismissDisabled(true)` so dragging never dismisses the sheet, and
///   `.hoyiTypeBoundary()` on every section to preserve Release `arm64` stack-depth safety.
struct ShotVideoAlignmentSheetView: View {
    @Bindable var store: AppShellStore
    let shotId: String
    let record: ShotMediaRecord
    let videoURL: URL
    let samples: [ShotPoint]
    let shotDurationMs: Int64
    let initialVideoTimeMs: Int64
    let photoWallpaper: Bool
    let onCommitted: (ShotMediaRecord, Int64) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var controller = ShotVideoPlaybackController()
    @State private var draftManualAdjustMs: Int64 = 0
    @State private var draftMethod: ShotMediaAlignmentMethod = .manual
    @State private var draftConfidence: Double? = nil
    @State private var pinnedRoi: ShotVideoStreamRoi? = nil
    @State private var isPickingRoi: Bool = false
    @State private var isAnalyzing: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusBanner: String? = nil
    @State private var statusIsWarning: Bool = false
    @State private var hapticSelectionTick: Int = 0
    @State private var hapticSuccessTick: Int = 0

    private var anchors: ShotVideoAlignmentAnchors {
        ShotVideoAlignmentAnchors.detect(points: samples, shotDurationMs: shotDurationMs)
    }

    private var effectiveShotDurationMs: Int64 {
        max(anchors.shotDurationMs, samples.map(\.elapsedMs).max() ?? 0, 1_000)
    }

    private var effectiveClipDurationMs: Int64 {
        max(controller.durationMs, record.durationMs, 1_000)
    }

    private var draftEffectiveOffsetMs: Int64 {
        record.videoStartOffsetMs + draftManualAdjustMs
    }

    private var syncedShotElapsedMs: Int64 {
        controller.currentVideoTimeMs + draftEffectiveOffsetMs
    }

    private var effectiveDisplayAspectRatio: Double {
        let baseSize: CGSize
        if let natural = controller.naturalDisplaySize, natural.width > 0, natural.height > 0 {
            baseSize = natural
        } else if record.width > 0 && record.height > 0 {
            baseSize = CGSize(width: record.width, height: record.height)
        } else {
            return 16.0 / 9.0
        }
        let rot = ShotMediaRecord.normalizedDisplayRotationDegrees(record.displayRotationDegrees)
        let displayW = (rot == 90 || rot == 270) ? Double(baseSize.height) : Double(baseSize.width)
        let displayH = (rot == 90 || rot == 270) ? Double(baseSize.width) : Double(baseSize.height)
        return max(0.35, min(3.0, displayW / max(1.0, displayH)))
    }

    var body: some View {
        GeometryReader { proxy in
            let isSideBySide = proxy.size.width >= 600 && proxy.size.width > proxy.size.height
            let isShortLandscape = isSideBySide && proxy.size.height < 460

            VStack(spacing: isShortLandscape ? 8 : 10) {
                headerBar
                    .hoyiTypeBoundary()

                if isSideBySide {
                    HStack(alignment: .top, spacing: 14) {
                        videoPane(
                            viewportHeight: max(180, proxy.size.height - (isShortLandscape ? 116 : 154)),
                            compact: isShortLandscape
                        )
                        .frame(maxWidth: .infinity)
                        .hoyiTypeBoundary()

                        controlsColumn(
                            curveHeight: isShortLandscape ? 92 : 138,
                            compact: isShortLandscape
                        )
                        .frame(maxWidth: .infinity)
                        .hoyiTypeBoundary()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else {
                    let videoH = min(236, max(156, proxy.size.height * 0.30))
                    let curveH = min(124, max(96, proxy.size.height * 0.16))
                    VStack(spacing: 8) {
                        videoPane(viewportHeight: videoH, compact: true)
                            .hoyiTypeBoundary()

                        controlsColumn(curveHeight: curveH, compact: true)
                            .hoyiTypeBoundary()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(theme.page.ignoresSafeArea())
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_video_alignment_sheet_root")
        .interactiveDismissDisabled(true)
        .hoyiHaptic(.selection, trigger: hapticSelectionTick)
        .hoyiHaptic(.success, trigger: hapticSuccessTick)
        .task {
            draftManualAdjustMs = record.manualOffsetAdjustMs
            draftMethod = record.alignmentMethod ?? (record.manualOffsetAdjustMs == 0 ? .hardware : .manual)
            draftConfidence = record.autoAlignConfidence
            pinnedRoi = store.rememberedStreamAlignmentRoi(forSourceKind: record.sourceKind)
            await controller.load(url: videoURL, fallbackDurationMs: record.durationMs)
            let seekStart = initialVideoTimeMs > 0
                ? initialVideoTimeMs
                : max(Int64(0), (anchors.firstDripMs ?? 0) - draftEffectiveOffsetMs)
            if seekStart > 0 && seekStart < effectiveClipDurationMs {
                controller.seekPrecise(videoTimeMs: seekStart)
            }
        }
        .onDisappear {
            controller.teardown()
        }
    }

    // MARK: - Header Bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                controller.pause()
                dismiss()
            } label: {
                Text(strings.bi("取消", "Cancel"))
                    .hoyiTypography(.caption, weightOverride: 600, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(isSaving)
            .accessibilityIdentifier("video_align_sheet_cancel_button")

            Spacer(minLength: 4)

            VStack(spacing: 1) {
                Text(strings.bi("同屏时间校准", "Sync Alignment"))
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Text(verbatim: "\(strings.bi("微调", "Adjust")) \(Self.formatSignedOffset(draftManualAdjustMs)) · \(strings.bi("总偏移", "Total")) \(Self.formatSignedOffset(draftEffectiveOffsetMs))")
                    .hoyiNumericReadout(.navBottomLabel, weightOverride: 600, rounded: false)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer(minLength: 4)

            Button {
                Task { await commitAndDismiss() }
            } label: {
                HStack(spacing: 5) {
                    if isSaving {
                        ProgressView().controlSize(.small)
                    }
                    Text(strings.bi("完成", "Save"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                }
                .padding(.horizontal, 14)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(isSaving || isAnalyzing)
            .accessibilityIdentifier("video_align_sheet_done_button")
        }
    }

    // MARK: - Video Pane

    private func videoPane(viewportHeight: CGFloat, compact: Bool) -> some View {
        ZStack {
            GeometryReader { geo in
                let boxW = Double(geo.size.width)
                let boxH = Double(geo.size.height)

                ZStack {
                    ShotVideoPlayerLayerView(
                        player: controller.player,
                        rotationDegrees: record.displayRotationDegrees
                    )
                    .frame(width: geo.size.width, height: geo.size.height)
                    .background(Color.black)

                    // Remembered / user-tapped portafilter stream ROI focus reticle.
                    if let roi = pinnedRoi {
                        let rect = ShotVideoRoiCoordinateMapper.overlayRectInContainer(
                            roi: roi,
                            containerWidth: boxW,
                            containerHeight: boxH,
                            displayAspectRatio: effectiveDisplayAspectRatio
                        )
                        ZStack {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(
                                    theme.preheatAmber,
                                    style: StrokeStyle(lineWidth: 2, dash: [5, 3])
                                )
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(theme.preheatAmber.opacity(0.12))
                                )
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(theme.preheatAmber)
                        }
                        .frame(width: max(28, rect.width), height: max(28, rect.height))
                        .position(x: rect.x + rect.width * 0.5, y: rect.y + rect.height * 0.5)
                        .allowsHitTesting(false)
                    }

                    if !controller.isPlaying && !isPickingRoi {
                        Circle()
                            .fill(Color.black.opacity(0.42))
                            .frame(width: 48, height: 48)
                            .overlay(
                                Image(systemName: "play.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .offset(x: 1.5)
                            )
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { location in
                    if isPickingRoi {
                        if let nextRoi = ShotVideoRoiCoordinateMapper.roiFromContainerTap(
                            tapX: Double(location.x),
                            tapY: Double(location.y),
                            containerWidth: boxW,
                            containerHeight: boxH,
                            displayAspectRatio: effectiveDisplayAspectRatio
                        ) {
                            hapticSuccessTick &+= 1
                            pinnedRoi = nextRoi
                            isPickingRoi = false
                            statusBanner = strings.bi(
                                "已锁定粉碗液柱区（同机位自动记忆），点「智能自动对齐」精准匹配。",
                                "Stream area pinned & remembered for this camera. Tap Smart Auto-Align."
                            )
                            statusIsWarning = false
                            Task {
                                await store.saveRememberedStreamAlignmentRoi(nextRoi, forSourceKind: record.sourceKind)
                            }
                        }
                    } else {
                        hapticSelectionTick &+= 1
                        controller.togglePlayPause()
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: viewportHeight)

            VStack {
                HStack {
                    Text(verbatim: "\(strings.bi("曲线", "Shot")) \(Self.formatSeconds(syncedShotElapsedMs))")
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                    Spacer()
                    if isPickingRoi {
                        Text(strings.bi("轻点粉碗 / 液柱", "Tap Stream"))
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.black)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(theme.preheatAmber))
                    } else {
                        Text(verbatim: "\(strings.bi("视频", "Video")) \(Self.formatSeconds(controller.currentVideoTimeMs))")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                    }
                }
                .padding(8)
                .allowsHitTesting(false)

                Spacer()

                HStack(spacing: 6) {
                    Button {
                        hapticSelectionTick &+= 1
                        controller.togglePlayPause()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Color.white)
                            .frame(width: 40, height: 34)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(controller.isPlaying ? strings.bi("暂停", "Pause") : strings.bi("播放", "Play"))

                    Button {
                        hapticSelectionTick &+= 1
                        controller.seekPrecise(videoTimeMs: max(0, controller.currentVideoTimeMs - 100))
                    } label: {
                        Text(verbatim: "-0.1s")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .frame(height: 34)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.bi("画面后退 0.1 秒", "Step video back 0.1s"))

                    Button {
                        hapticSelectionTick &+= 1
                        controller.seekPrecise(videoTimeMs: min(effectiveClipDurationMs, controller.currentVideoTimeMs + 100))
                    } label: {
                        Text(verbatim: "+0.1s")
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 8)
                            .frame(height: 34)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.bi("画面前进 0.1 秒", "Step video forward 0.1s"))

                    Spacer(minLength: 4)

                    Button {
                        hapticSelectionTick &+= 1
                        controller.pause()
                        isPickingRoi.toggle()
                        if isPickingRoi {
                            statusBanner = strings.bi(
                                "请在上方视频画面中轻点粉碗底部或液柱位置，屏蔽机身反光干扰。",
                                "Tap the portafilter basket or espresso stream in the video to ignore chrome reflections."
                            )
                            statusIsWarning = false
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "scope")
                                .font(.system(size: 11, weight: .bold))
                            Text(
                                isPickingRoi
                                    ? strings.bi("点画面…", "Tap…")
                                    : (pinnedRoi != nil ? strings.bi("重选液柱", "Move ROI") : strings.bi("框选液柱", "Pin Stream"))
                            )
                            .font(.system(size: 11, weight: .bold))
                            .lineLimit(1)
                        }
                        .foregroundStyle(isPickingRoi ? Color.black : Color.white)
                        .padding(.horizontal, 9)
                        .frame(height: 34)
                        .background(
                            Capsule(style: .continuous)
                                .fill(
                                    isPickingRoi
                                        ? theme.preheatAmber
                                        : (pinnedRoi != nil ? theme.primary.opacity(0.90) : Color.black.opacity(0.62))
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("video_align_sheet_roi_toggle")

                    if pinnedRoi != nil {
                        Button {
                            hapticSelectionTick &+= 1
                            pinnedRoi = nil
                            isPickingRoi = false
                            statusBanner = strings.bi("已清除液柱框选，恢复全画面自动识别。", "Cleared pinned stream area; using full-frame auto mode.")
                            statusIsWarning = false
                            Task {
                                await store.saveRememberedStreamAlignmentRoi(nil, forSourceKind: record.sourceKind)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 28, height: 34)
                                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.bi("清除液柱框选", "Clear pinned stream area"))
                        .accessibilityIdentifier("video_align_sheet_roi_clear")
                    }

                    Button {
                        hapticSelectionTick &+= 1
                        controller.toggleSpeed()
                    } label: {
                        Text(verbatim: controller.isHalfSpeed ? "0.5×" : "1×")
                            .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 9)
                            .frame(height: 34)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(controller.isHalfSpeed ? theme.primary.opacity(0.92) : Color.black.opacity(0.62))
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(strings.bi("切换播放倍速", "Toggle playback speed"))
                }
                .padding(.horizontal, 8)
                .padding(.bottom, compact ? 6 : 8)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                .strokeBorder(isPickingRoi ? theme.preheatAmber : theme.cardBorderStroke, lineWidth: isPickingRoi ? 1.5 : 0.75)
        )
    }

    // MARK: - Controls Column (Mini Curve + Auto-Align + Anchors + Precision Nudges)

    private func controlsColumn(curveHeight: CGFloat, compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            ShotVideoSyncMiniCurveView(
                samples: samples,
                anchors: anchors,
                shotDurationMs: effectiveShotDurationMs,
                cursorElapsedMs: syncedShotElapsedMs,
                videoWindowStartMs: draftEffectiveOffsetMs,
                videoWindowEndMs: draftEffectiveOffsetMs + effectiveClipDurationMs,
                height: curveHeight,
                photoWallpaper: photoWallpaper,
                onScrubShotElapsedMs: { targetShotElapsedMs in
                    let targetVideoMs = max(Int64(0), min(effectiveClipDurationMs, targetShotElapsedMs - draftEffectiveOffsetMs))
                    controller.seekPrecise(videoTimeMs: targetVideoMs)
                }
            )
            .hoyiTypeBoundary()

            smartAutoAlignRow
                .hoyiTypeBoundary()

            semanticAnchorRow
                .hoyiTypeBoundary()

            precisionNudgeRow
                .hoyiTypeBoundary()

            if let statusBanner, !statusBanner.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: statusIsWarning ? "exclamationmark.triangle.fill" : "sparkles")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(statusIsWarning ? theme.preheatAmber : theme.success)
                    Text(statusBanner)
                        .hoyiTypography(.navBottomLabel, weightOverride: 550)
                        .foregroundStyle(theme.ink)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(statusIsWarning ? .semanticWarning : .innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                .hoyiTypeBoundary()
            }
        }
    }

    private var smartAutoAlignRow: some View {
        HStack(spacing: 8) {
            Button {
                Task { await runVisualAutoAlign() }
            } label: {
                HStack(spacing: 6) {
                    if isAnalyzing {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(
                        isAnalyzing
                            ? strings.bi("正在分析液柱与曲线…", "Matching stream & curve…")
                            : strings.bi("智能自动对齐", "Smart Auto-Align")
                    )
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
            .disabled(isAnalyzing || isSaving || samples.isEmpty)
            .accessibilityIdentifier("video_align_sheet_auto_button")

            Button {
                hapticSelectionTick &+= 1
                draftManualAdjustMs = 0
                draftMethod = .hardware
                draftConfidence = nil
                statusBanner = strings.bi("已重置为录制硬件时间偏移。", "Reset to hardware capture offset.")
                statusIsWarning = false
            } label: {
                Text(strings.bi("重置", "Reset"))
                    .hoyiTypography(.caption, weightOverride: 600, singleLine: true)
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(isAnalyzing || isSaving || draftManualAdjustMs == 0)
            .accessibilityIdentifier("video_align_sheet_reset_button")
        }
    }

    private var semanticAnchorRow: some View {
        HStack(spacing: 8) {
            Button {
                if let dripMs = anchors.firstDripMs {
                    snapCurrentFrame(toShotElapsedMs: dripMs, labelZh: "首滴", labelEn: "First Drip")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "drop.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.flow)
                    Text(
                        anchors.firstDripMs.map { ms in
                            strings.bi("此帧=首滴 \(Self.formatSeconds(ms))", "Frame = Drip \(Self.formatSeconds(ms))")
                        } ?? strings.bi("无首滴点", "No Drip")
                    )
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(anchors.firstDripMs == nil || isAnalyzing || isSaving)
            .accessibilityIdentifier("video_align_sheet_anchor_drip")

            Button {
                if let stopMs = anchors.pumpStopMs {
                    snapCurrentFrame(toShotElapsedMs: stopMs, labelZh: "停泵", labelEn: "Pump Stop")
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.pressure)
                    Text(
                        anchors.pumpStopMs.map { ms in
                            strings.bi("此帧=停泵 \(Self.formatSeconds(ms))", "Frame = Stop \(Self.formatSeconds(ms))")
                        } ?? strings.bi("无停泵点", "No Stop")
                    )
                    .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(anchors.pumpStopMs == nil || isAnalyzing || isSaving)
            .accessibilityIdentifier("video_align_sheet_anchor_stop")
        }
    }

    private var precisionNudgeRow: some View {
        HStack(spacing: 6) {
            nudgeButton(label: "-0.5s", deltaMs: -500, id: "video_align_sheet_nudge_m500")
            nudgeButton(label: "-0.1s", deltaMs: -100, id: "video_align_sheet_nudge_m100")
            nudgeButton(label: "+0.1s", deltaMs: 100, id: "video_align_sheet_nudge_p100")
            nudgeButton(label: "+0.5s", deltaMs: 500, id: "video_align_sheet_nudge_p500")
        }
    }

    private func nudgeButton(label: String, deltaMs: Int64, id: String) -> some View {
        Button {
            hapticSelectionTick &+= 1
            draftManualAdjustMs += deltaMs
            draftMethod = .manual
            draftConfidence = nil
        } label: {
            Text(verbatim: label)
                .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .disabled(isAnalyzing || isSaving)
        .accessibilityIdentifier(id)
    }

    // MARK: - Actions

    private func snapCurrentFrame(toShotElapsedMs anchorMs: Int64, labelZh: String, labelEn: String) {
        hapticSuccessTick &+= 1
        draftManualAdjustMs = ShotVideoAlignmentAnchors.manualAdjustMs(
            forVideoTimeMs: controller.currentVideoTimeMs,
            alignedToShotElapsedMs: anchorMs,
            hardwareVideoStartOffsetMs: record.videoStartOffsetMs
        )
        draftMethod = .anchor
        draftConfidence = nil
        statusBanner = strings.bi(
            "已将当前画面（\(Self.formatSeconds(controller.currentVideoTimeMs))）对齐至曲线\(labelZh)（\(Self.formatSeconds(anchorMs))）。",
            "Snapped video \(Self.formatSeconds(controller.currentVideoTimeMs)) to curve \(labelEn) (\(Self.formatSeconds(anchorMs)))."
        )
        statusIsWarning = false
    }

    private func runVisualAutoAlign() async {
        guard !isAnalyzing else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }
        controller.pause()
        hapticSelectionTick &+= 1

        guard let estimate = await store.estimateShotVideoAutoAlignment(
            forShotId: shotId,
            samples: samples,
            shotDurationMs: effectiveShotDurationMs,
            pinnedDisplayRoi: pinnedRoi,
            allowFallbackToAuto: pinnedRoi == nil
        ) else {
            statusBanner = strings.bi(
                "当前片段或曲线数据不足，可拖动下方曲线定位首滴后点击「此帧=首滴」。",
                "Not enough telemetry or video frames. Scrub to first drip and tap Frame = Drip."
            )
            statusIsWarning = true
            return
        }

        let pct = Int((estimate.correlation * 100.0).rounded())
        switch estimate.confidence {
        case .high, .medium:
            hapticSuccessTick &+= 1
            draftManualAdjustMs = estimate.suggestedDeltaMs
            draftMethod = .visualAuto
            draftConfidence = estimate.correlation
            let tierText = estimate.confidence == .high
                ? strings.bi("高置信度", "High confidence")
                : strings.bi("中等置信度", "Medium confidence")
            statusBanner = strings.bi(
                "已自动匹配（\(tierText) \(pct)%，调整 \(Self.formatSignedOffset(estimate.suggestedDeltaMs))），可直接点完成或微调。",
                "Matched (\(tierText) \(pct)%, shift \(Self.formatSignedOffset(estimate.suggestedDeltaMs))). Tap Save or fine-tune."
            )
            statusIsWarning = false
            if let dripMs = anchors.firstDripMs {
                let targetVideoMs = max(Int64(0), min(effectiveClipDurationMs, dripMs - draftEffectiveOffsetMs))
                controller.seekPrecise(videoTimeMs: targetVideoMs)
            }

        case .low:
            if estimate.shakeFraction > 0.78 && estimate.correlation < 0.05 {
                statusBanner = strings.bi(
                    "检测到整幅画面剧烈晃动，未自动改动；请将画面停在首滴并点「此帧=首滴」。",
                    "Strong whole-frame camera shake detected. Pause on first drip and tap Frame = Drip."
                )
            } else if pinnedRoi == nil {
                statusBanner = strings.bi(
                    "远距或反光导致边缘匹配偏低（\(pct)%），未改动；点「框选液柱」轻点粉碗位置后再试，或直接点「此帧=首滴」。",
                    "Low edge match (\(pct)%) due to distance or reflections. Tap Pin Stream on the basket and retry, or tap Frame = Drip."
                )
            } else {
                statusBanner = strings.bi(
                    "当前框选区液柱边缘匹配偏低（\(pct)%），未改动；可点「重选液柱」微调框位，或直接停在首滴点「此帧=首滴」。",
                    "Low stream edge match (\(pct)%) inside pinned box. Tap Move ROI to adjust, or snap to Frame = Drip."
                )
            }
            statusIsWarning = true

        case .insufficientSignal:
            statusBanner = strings.bi(
                "有效液柱动态信号较弱，未自动改动；请点「框选液柱」对准粉碗，或用「此帧=首滴 / 停泵」一键对齐。",
                "Weak stream contrast detected. Tap Pin Stream on the basket or use Frame = Drip / Stop."
            )
            statusIsWarning = true
        }
    }

    private func commitAndDismiss() async {
        guard !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        controller.pause()
        hapticSuccessTick &+= 1

        do {
            let updated = try await store.updateShotMediaManualOffset(
                adjustMs: draftManualAdjustMs,
                markCalibrated: true,
                alignmentMethod: draftMethod,
                autoAlignConfidence: draftConfidence,
                forShotId: shotId
            )
            onCommitted(updated, controller.currentVideoTimeMs)
            dismiss()
        } catch {
            statusBanner = strings.bi("保存校准失败，请重试。", "Could not save alignment. Please try again.")
            statusIsWarning = true
        }
    }

    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    private static func formatSeconds(_ ms: Int64) -> String {
        String(format: "%.1fs", locale: posixLocale, Double(ms) / 1_000.0)
    }

    private static func formatSignedOffset(_ ms: Int64) -> String {
        let sec = Double(ms) / 1_000.0
        if ms > 0 {
            return String(format: "+%.1fs", locale: posixLocale, sec)
        }
        return String(format: "%.1fs", locale: posixLocale, sec)
    }
}

// MARK: - Lightweight Synchronized Mini Telemetry Curve Canvas

/// Compact real-time telemetry curve rendered directly beneath the video in `ShotVideoAlignmentSheetView`.
/// Displays pressure, beverage flow (or machine flow), first-drip & pump-stop anchor lines,
/// active video overlap highlight, and a draggable playhead via `HorizontalChartScrubOverlay`.
private struct ShotVideoSyncMiniCurveView: View {
    let samples: [ShotPoint]
    let anchors: ShotVideoAlignmentAnchors
    let shotDurationMs: Int64
    let cursorElapsedMs: Int64
    let videoWindowStartMs: Int64
    let videoWindowEndMs: Int64
    let height: CGFloat
    let photoWallpaper: Bool
    let onScrubShotElapsedMs: (Int64) -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var sortedSamples: [ShotPoint] {
        samples.sorted { $0.elapsedMs < $1.elapsedMs }
    }

    var body: some View {
        let sorted = sortedSamples
        let outflow = ShotVideoAlignmentAnchors.outflowSeries(points: sorted)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Circle().fill(theme.pressure).frame(width: 6, height: 6)
                    Text(strings.bi("压力", "P"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 600, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
                HStack(spacing: 4) {
                    Circle().fill(theme.flow).frame(width: 6, height: 6)
                    Text(outflow.usesScaleOutflow ? strings.bi("出液", "Outflow") : strings.bi("流速", "Flow"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 600, singleLine: true)
                        .foregroundStyle(theme.muted)
                }
                Spacer(minLength: 4)
                Text(strings.bi("左右拖动曲线同步定帧", "Drag curve to scrub frame"))
                    .hoyiTypography(.navBottomLabel, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)

            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let h = max(1, geo.size.height)
                let maxMs = Double(max(shotDurationMs, 1_000))

                ZStack {
                    Canvas { ctx, size in
                        drawMiniCurves(in: &ctx, size: size, maxMs: maxMs, sorted: sorted, outflowValues: outflow.values)
                    }

                    HorizontalChartScrubOverlay(
                        onDragX: { x in
                            let clamped = min(max(0, x), w)
                            let ratio = Double(clamped / w)
                            let targetMs = Int64((ratio * maxMs).rounded())
                            onScrubShotElapsedMs(targetMs)
                        }
                    )
                }
                .frame(width: w, height: h)
            }
            .frame(height: max(68, height - 26))
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(strings.bi("同步迷你萃取曲线，左右拖动可定位画面", "Synchronized mini extraction curve"))
        .accessibilityIdentifier("video_align_sheet_mini_curve")
    }

    private func drawMiniCurves(
        in ctx: inout GraphicsContext,
        size: CGSize,
        maxMs: Double,
        sorted: [ShotPoint],
        outflowValues: [Double]
    ) {
        let w = size.width
        let h = size.height
        let topPad: CGFloat = 14
        let bottomPad: CGFloat = 6
        let plotH = max(10, h - topPad - bottomPad)

        func xFor(_ ms: Int64) -> CGFloat {
            let ratio = min(1.0, max(0.0, Double(ms) / maxMs))
            return CGFloat(ratio) * w
        }

        // 1. Subtle highlight for recorded video time span projected onto shot timeline.
        let winStartX = xFor(max(0, videoWindowStartMs))
        let winEndX = xFor(min(Int64(maxMs), videoWindowEndMs))
        if winEndX > winStartX {
            let rect = CGRect(x: winStartX, y: topPad, width: winEndX - winStartX, height: plotH)
            ctx.fill(Path(rect), with: .color(theme.pressure.opacity(theme.isDark ? 0.09 : 0.06)))
        }

        // 2. Pressure & Outflow paths (fixed canonical scales: 12 bar, 4.5 g/s cup outflow or 6 mL/s).
        if sorted.count >= 2 && outflowValues.count == sorted.count {
            let flowCeiling = max(4.0, (outflowValues.max() ?? 0) * 1.15)
            var pressurePath = Path()
            var flowPath = Path()
            var firstP = true
            var firstF = true

            for idx in sorted.indices {
                let pt = sorted[idx]
                let x = xFor(pt.elapsedMs)
                let pNorm = min(1.0, max(0.0, Double(max(0, pt.pressureTenthsBar)) / 120.0))
                let py = topPad + plotH * CGFloat(1.0 - pNorm)
                if firstP {
                    pressurePath.move(to: CGPoint(x: x, y: py))
                    firstP = false
                } else {
                    pressurePath.addLine(to: CGPoint(x: x, y: py))
                }

                let fNorm = min(1.0, max(0.0, outflowValues[idx] / flowCeiling))
                let fy = topPad + plotH * CGFloat(1.0 - fNorm)
                if firstF {
                    flowPath.move(to: CGPoint(x: x, y: fy))
                    firstF = false
                } else {
                    flowPath.addLine(to: CGPoint(x: x, y: fy))
                }
            }

            ctx.stroke(flowPath, with: .color(theme.flow.opacity(0.88)), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
            ctx.stroke(pressurePath, with: .color(theme.pressure), style: StrokeStyle(lineWidth: 2.0, lineJoin: .round))
        }

        // 3. Semantic anchor dashed markers (First Drip & Pump Stop).
        if let dripMs = anchors.firstDripMs {
            let dx = xFor(dripMs)
            var p = Path()
            p.move(to: CGPoint(x: dx, y: topPad))
            p.addLine(to: CGPoint(x: dx, y: topPad + plotH))
            ctx.stroke(p, with: .color(theme.flow.opacity(0.8)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            let tag = Text(strings.bi("首滴", "Drip"))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.flow)
            ctx.draw(tag, at: CGPoint(x: min(w - 16, max(16, dx)), y: 6))
        }

        if let stopMs = anchors.pumpStopMs {
            let sx = xFor(stopMs)
            var p = Path()
            p.move(to: CGPoint(x: sx, y: topPad))
            p.addLine(to: CGPoint(x: sx, y: topPad + plotH))
            ctx.stroke(p, with: .color(theme.pressure.opacity(0.7)), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            let tag = Text(strings.bi("停泵", "Stop"))
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(theme.pressure)
            ctx.draw(tag, at: CGPoint(x: min(w - 16, max(16, sx)), y: 6))
        }

        // 4. Live playhead cursor.
        let cursorX = xFor(cursorElapsedMs)
        var cursorPath = Path()
        cursorPath.move(to: CGPoint(x: cursorX, y: topPad - 2))
        cursorPath.addLine(to: CGPoint(x: cursorX, y: topPad + plotH))
        ctx.stroke(cursorPath, with: .color(theme.alarm), style: StrokeStyle(lineWidth: 2.2))

        let dotRect = CGRect(x: cursorX - 3.5, y: topPad - 5.5, width: 7, height: 7)
        ctx.fill(Path(ellipseIn: dotRect), with: .color(theme.alarm))
    }
}
