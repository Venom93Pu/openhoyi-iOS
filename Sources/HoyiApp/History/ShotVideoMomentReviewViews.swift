@preconcurrency import AVFoundation
import Foundation
import HoyiAI
import HoyiData
import HoyiPresentation
import Observation
import Photos
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
import UniformTypeIdentifiers

// MARK: - External Video Seek Command

/// Command issued by AI evidence thumbnails or timeline moment pins to seek
/// `ShotVideoPlaybackPanelView` to an exact shot moment and start playback at `playbackRate`.
struct ShotVideoSeekCommand: Equatable, Sendable {
    let id: UUID
    let shotElapsedMs: Int64
    let playbackRate: Float

    init(
        id: UUID = UUID(),
        shotElapsedMs: Int64,
        playbackRate: Float = 0.5
    ) {
        self.id = id
        self.shotElapsedMs = max(0, shotElapsedMs)
        self.playbackRate = playbackRate
    }
}

// MARK: - Shared Video Moment Thumbnail Cache (Upright Display Rotation + NSCache)

#if canImport(UIKit)
private final class ShotVideoThumbnailNSCacheBox: @unchecked Sendable {
    private let storage = NSCache<NSString, UIImage>()

    init() {
        storage.countLimit = 96
        storage.totalCostLimit = 24 * 1024 * 1024
    }

    func object(forKey key: String) -> UIImage? {
        storage.object(forKey: key as NSString)
    }

    func setObject(_ image: UIImage, forKey key: String) {
        let bytesPerPixel = 4
        let cost = max(1, Int(image.size.width * image.size.height * image.scale * image.scale) * bytesPerPixel)
        storage.setObject(image, forKey: key as NSString, cost: cost)
    }
}

private actor ShotVideoMomentThumbnailCache {
    static let shared = ShotVideoMomentThumbnailCache()

    private let cache = ShotVideoThumbnailNSCacheBox()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    func thumbnail(
        videoURL: URL,
        sha256: String,
        videoTimeMs: Int64,
        clipDurationMs: Int64,
        displayRotationDegrees: Int
    ) async -> UIImage? {
        let normalizedRotation = ShotMediaRecord.normalizedDisplayRotationDegrees(displayRotationDegrees)
        let bucketMs = max(Int64(0), (videoTimeMs / 50) * 50)
        let key = "\(videoURL.path)|\(sha256)|\(bucketMs)|\(normalizedRotation)"

        if let cached = cache.object(forKey: key) {
            return cached
        }
        if let existingTask = inFlight[key] {
            return await existingTask.value
        }

        let task = Task<UIImage?, Never> {
            await Self.decodeThumbnail(
                videoURL: videoURL,
                videoTimeMs: max(0, videoTimeMs),
                clipDurationMs: clipDurationMs,
                rotationDegrees: normalizedRotation
            )
        }
        inFlight[key] = task
        let image = await task.value
        inFlight[key] = nil
        if let image {
            cache.setObject(image, forKey: key)
        }
        return image
    }

    private static func decodeThumbnail(
        videoURL: URL,
        videoTimeMs: Int64,
        clipDurationMs: Int64,
        rotationDegrees: Int
    ) async -> UIImage? {
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            return nil
        }

        let asset = AVURLAsset(url: videoURL)
        let maxSeekMs: Int64
        if let duration = try? await asset.load(.duration) {
            let seconds = CMTimeGetSeconds(duration)
            if seconds.isFinite && seconds > 0 {
                maxSeekMs = max(Int64(0), Int64((seconds * 1_000.0).rounded(.down)) - 33)
            } else {
                maxSeekMs = max(Int64(0), clipDurationMs)
            }
        } else {
            maxSeekMs = max(Int64(0), clipDurationMs)
        }

        let clampedMs = maxSeekMs > 0 ? min(maxSeekMs, videoTimeMs) : videoTimeMs
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 360, height: 360)
        let tolerance = CMTime(value: 80, timescale: 1_000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let requestTime = CMTime(value: clampedMs, timescale: 1_000)
        let rawCGImage: CGImage?
        if let extracted = try? await generator.image(at: requestTime) {
            rawCGImage = extracted.image
        } else if clampedMs > 0 {
            let retryTime = CMTime(value: max(Int64(0), clampedMs - 200), timescale: 1_000)
            rawCGImage = try? await generator.image(at: retryTime).image
        } else {
            rawCGImage = nil
        }

        guard let rawCGImage else { return nil }
        let uprightCGImage = ShotVideoContactSheetRenderer.rotateImageClockwiseIfNeeded(
            rawCGImage,
            degrees: rotationDegrees
        )
        return UIImage(cgImage: uprightCGImage)
    }
}
#endif

// MARK: - 1. Horizontal Calibrated Video Evidence Strip

/// Horizontal scrollable strip of calibrated, displayRotationDegrees-upright video thumbnails
/// anchored to AI or physics shot moments. Shared by both History detail and HOYI.AI messages.
struct ShotVideoEvidenceStripView: View {
    let moments: [ShotReviewVideoMoment]
    let mediaRecord: ShotMediaRecord
    let videoURL: URL
    let isChinese: Bool
    let onSelectMoment: (ShotReviewVideoMoment) -> Void

    var body: some View {
        if !moments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(moments) { moment in
                        ShotVideoEvidenceThumbnailCard(
                            moment: moment,
                            mediaRecord: mediaRecord,
                            videoURL: videoURL,
                            isChinese: isChinese,
                            onSelect: {
                                onSelectMoment(moment)
                            }
                        )
                    }
                }
                .padding(.vertical, 2)
            }
            .hoyiTypeBoundary()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("shot_video_evidence_strip")
        }
    }
}

private struct ShotVideoEvidenceThumbnailCard: View {
    let moment: ShotReviewVideoMoment
    let mediaRecord: ShotMediaRecord
    let videoURL: URL
    let isChinese: Bool
    let onSelect: () -> Void

    @Environment(\.hoyiTheme) private var theme
    #if canImport(UIKit)
    @State private var thumbnail: UIImage? = nil
    #endif
    @State private var didAttemptLoad: Bool = false

    private var toneColor: Color {
        switch moment.tone {
        case .deviation:
            return theme.alarm
        case .highlight:
            return theme.success
        case .neutral:
            return theme.muted
        }
    }

    private var timestampLabel: String {
        ShotVideoMomentFormatting.secondsLabel(moment.shotElapsedMs)
    }

    private var loadTaskId: String {
        "\(videoURL.path)|\(mediaRecord.sha256)|\(moment.videoTimeMs)|\(mediaRecord.displayRotationDegrees)"
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack {
                    Color.black

                    #if canImport(UIKit)
                    if let thumbnail {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 132, height: 78)
                            .clipped()
                    } else if didAttemptLoad {
                        Image(systemName: "film")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.55))
                    } else {
                        ProgressView()
                            .tint(Color.white.opacity(0.75))
                            .controlSize(.small)
                    }
                    #else
                    Image(systemName: "film")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.55))
                    #endif

                    VStack {
                        HStack {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(toneColor)
                                    .frame(width: 6, height: 6)
                                Text(verbatim: timestampLabel)
                                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(Color.white)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.68)))

                            Spacer(minLength: 0)
                        }
                        Spacer(minLength: 0)
                        HStack {
                            Spacer(minLength: 0)
                            Circle()
                                .fill(Color.black.opacity(0.62))
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Image(systemName: "play.fill")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(Color.white)
                                        .offset(x: 0.75)
                                )
                        }
                    }
                    .padding(5)
                }
                .frame(width: 132, height: 78)
                .clipped()

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(toneColor)
                            .frame(width: 5.5, height: 5.5)
                        Text(moment.title)
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                    }
                    if !moment.excerpt.isEmpty && moment.excerpt != moment.title {
                        Text(moment.excerpt)
                            .hoyiTypography(.navBottomLabel, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(width: 132, alignment: .leading)
                .background(theme.surface)
            }
            .frame(width: 132)
            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .strokeBorder(
                        moment.tone == .deviation
                            ? theme.alarm.opacity(0.45)
                            : theme.cardBorderStroke,
                        lineWidth: moment.tone == .deviation ? 1.0 : 0.75
                    )
            )
        }
        .buttonStyle(.hoyiChrome(scaleOnPress: true))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            isChinese
                ? "\(timestampLabel) \(moment.title)，点击查看关键帧视频"
                : "\(timestampLabel) \(moment.title), tap to inspect video moment"
        )
        .accessibilityIdentifier("shot_video_evidence_moment_\(moment.id)")
        .task(id: loadTaskId) {
            didAttemptLoad = false
            #if canImport(UIKit)
            let loaded = await ShotVideoMomentThumbnailCache.shared.thumbnail(
                videoURL: videoURL,
                sha256: mediaRecord.sha256,
                videoTimeMs: moment.videoTimeMs,
                clipDurationMs: mediaRecord.durationMs,
                displayRotationDegrees: mediaRecord.displayRotationDegrees
            )
            if !Task.isCancelled {
                thumbnail = loaded
                didAttemptLoad = true
            }
            #else
            didAttemptLoad = true
            #endif
        }
        .hoyiTypeBoundary()
    }
}

// MARK: - 2. In-Place Moment Loop Verification Sheet (HOYI.AI & History)

/// In-place `±2.0s` slow-motion looping verification sheet opened directly inside HOYI.AI
/// (without dismissing the AI conversation). Displays calibrated upright video, live
/// interpolated telemetry (pressure / flow / weight), `-0.2s` / `+0.2s` micro-step,
/// `0.25×` / `0.5×` / `1×` speed selector, prev/next moment switcher, and optional History jump.
struct ShotVideoMomentReviewSheetView: View {
    let initialMoment: ShotReviewVideoMoment
    let allMoments: [ShotReviewVideoMoment]
    let mediaRecord: ShotMediaRecord
    let videoURL: URL
    let shotPoints: [ShotPoint]
    let isChinese: Bool
    let onJumpToHistory: ((ShotReviewVideoMoment) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme

    @State private var controller = ShotMomentLoopPlayerController()
    @State private var selectedIndex: Int = 0
    @State private var hapticSelectionTick: Int = 0

    init(
        initialMoment: ShotReviewVideoMoment,
        allMoments: [ShotReviewVideoMoment],
        mediaRecord: ShotMediaRecord,
        videoURL: URL,
        shotPoints: [ShotPoint],
        isChinese: Bool,
        onJumpToHistory: ((ShotReviewVideoMoment) -> Void)? = nil
    ) {
        self.initialMoment = initialMoment
        self.allMoments = allMoments
        self.mediaRecord = mediaRecord
        self.videoURL = videoURL
        self.shotPoints = shotPoints
        self.isChinese = isChinese
        self.onJumpToHistory = onJumpToHistory
    }

    private var resolvedMoments: [ShotReviewVideoMoment] {
        if allMoments.isEmpty {
            return [initialMoment]
        }
        if allMoments.contains(where: { $0.id == initialMoment.id }) {
            return allMoments
        }
        return ([initialMoment] + allMoments).sorted { $0.shotElapsedMs < $1.shotElapsedMs }
    }

    private var currentMoment: ShotReviewVideoMoment {
        let list = resolvedMoments
        guard !list.isEmpty else { return initialMoment }
        let safeIndex = max(0, min(list.count - 1, selectedIndex))
        return list[safeIndex]
    }

    private var currentShotElapsedMs: Int64 {
        controller.currentVideoTimeMs + mediaRecord.effectiveVideoStartOffsetMs
    }

    private var liveTelemetry: ShotInterpolatedTelemetrySample? {
        ShotTelemetryInterpolator.sample(atElapsedMs: currentShotElapsedMs, in: shotPoints)
    }

    private var effectiveDisplayAspectRatio: CGFloat {
        let baseSize: CGSize
        if let natural = controller.naturalDisplaySize, natural.width > 0, natural.height > 0 {
            baseSize = natural
        } else if mediaRecord.width > 0 && mediaRecord.height > 0 {
            baseSize = CGSize(width: mediaRecord.width, height: mediaRecord.height)
        } else {
            return 16.0 / 9.0
        }
        let rot = ShotMediaRecord.normalizedDisplayRotationDegrees(mediaRecord.displayRotationDegrees)
        let displayW = (rot == 90 || rot == 270) ? baseSize.height : baseSize.width
        let displayH = (rot == 90 || rot == 270) ? baseSize.width : baseSize.height
        return max(0.35, min(3.0, displayW / max(1, displayH)))
    }

    private func localized(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
                .hoyiTypeBoundary()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    videoViewportSection
                        .hoyiTypeBoundary()

                    loopProgressBarSection
                        .hoyiTypeBoundary()

                    telemetryReadoutStrip
                        .hoyiTypeBoundary()

                    momentExcerptCard
                        .hoyiTypeBoundary()

                    transportAndSpeedSection
                        .hoyiTypeBoundary()

                    if resolvedMoments.count > 1 {
                        momentSwitcherSection
                            .hoyiTypeBoundary()
                    }
                }
                .padding(14)
                .hoyiReadableContentWidth(enabled: true)
            }
        }
        .background(theme.page.ignoresSafeArea())
        .hoyiTypeBoundary()
        .hoyiHaptic(.selection, trigger: hapticSelectionTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("shot_video_moment_review_sheet")
        .task {
            let list = resolvedMoments
            if let idx = list.firstIndex(where: { $0.id == initialMoment.id }) {
                selectedIndex = idx
            } else {
                selectedIndex = 0
            }
            await controller.load(
                url: videoURL,
                fallbackDurationMs: mediaRecord.durationMs,
                centerVideoMs: currentMoment.videoTimeMs
            )
        }
        .onDisappear {
            controller.teardown()
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(localized("关键瞬间复核", "Moment Verification"))
                        .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                    if resolvedMoments.count > 1 {
                        Text(verbatim: "\(selectedIndex + 1)/\(resolvedMoments.count)")
                            .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                    }
                }
                Text(verbatim: "\(ShotVideoMomentFormatting.secondsLabel(currentMoment.shotElapsedMs)) · \(currentMoment.title)")
                    .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let onJumpToHistory {
                Button {
                    hapticSelectionTick &+= 1
                    let moment = currentMoment
                    controller.pause()
                    dismiss()
                    onJumpToHistory(moment)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                        Text(localized("在历史中定位", "Locate in History"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .padding(.horizontal, 12)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("moment_review_jump_history_button")
            }

            Button {
                controller.pause()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .accessibilityLabel(localized("关闭", "Close"))
            .accessibilityIdentifier("moment_review_close_button")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(theme.surface)
        .overlay(alignment: .bottom) {
            HoyiHairlineDivider()
        }
    }

    private var videoViewportSection: some View {
        let isPortrait = effectiveDisplayAspectRatio < 0.9
        let height: CGFloat = isPortrait ? 320 : 248

        return ZStack {
            ShotVideoPlayerLayerView(
                player: controller.player,
                rotationDegrees: mediaRecord.displayRotationDegrees
            )
            .frame(maxWidth: .infinity)
            .frame(height: height)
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
                    Text(verbatim: "\(localized("曲线", "Shot")) \(ShotVideoMomentFormatting.secondsLabel(currentShotElapsedMs))")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))

                    Spacer(minLength: 4)

                    Text(verbatim: "±2.0s · \(ShotVideoMomentFormatting.speedLabel(controller.playbackRate))")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
                }
                .padding(10)

                Spacer(minLength: 0)
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            hapticSelectionTick &+= 1
            controller.togglePlayPause()
        }
    }

    private var loopProgressBarSection: some View {
        let spanMs = max(Int64(1), controller.loopEndMs - controller.loopStartMs)
        let progress = max(0.0, min(1.0, Double(controller.currentVideoTimeMs - controller.loopStartMs) / Double(spanMs)))
        let markerFraction = max(0.0, min(1.0, Double(currentMoment.videoTimeMs - controller.loopStartMs) / Double(spanMs)))
        let toneColor = momentToneColor(currentMoment.tone)

        return VStack(spacing: 4) {
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                ZStack(alignment: .leading) {
                    Capsule(style: .continuous)
                        .fill(theme.innerCellFill)
                        .frame(height: 6)

                    Capsule(style: .continuous)
                        .fill(theme.pressure.opacity(0.85))
                        .frame(width: max(6, width * progress), height: 6)

                    Circle()
                        .fill(toneColor)
                        .frame(width: 11, height: 11)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5))
                        .position(x: max(6, min(width - 6, width * markerFraction)), y: 11)
                }
                .frame(height: 22)
                .contentShape(Rectangle())
                .onTapGesture { point in
                    hapticSelectionTick &+= 1
                    let frac = max(0.0, min(1.0, Double(point.x / width)))
                    let targetMs = controller.loopStartMs + Int64((Double(spanMs) * frac).rounded())
                    controller.seekPrecise(videoTimeMs: targetMs)
                }
            }
            .frame(height: 22)

            HStack {
                Text(verbatim: ShotVideoMomentFormatting.secondsLabel(controller.loopStartMs + mediaRecord.effectiveVideoStartOffsetMs))
                    .hoyiNumericReadout(.navBottomLabel, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
                Spacer()
                Text(verbatim: "\(localized("锚点", "Anchor")) \(ShotVideoMomentFormatting.secondsLabel(currentMoment.shotElapsedMs))")
                    .hoyiNumericReadout(.navBottomLabel, weightOverride: 700, rounded: false)
                    .foregroundStyle(toneColor)
                Spacer()
                Text(verbatim: ShotVideoMomentFormatting.secondsLabel(controller.loopEndMs + mediaRecord.effectiveVideoStartOffsetMs))
                    .hoyiNumericReadout(.navBottomLabel, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
            }
        }
        .padding(.horizontal, 2)
    }

    private var telemetryReadoutStrip: some View {
        let sample = liveTelemetry
        let pressureText = sample.map { ShotVideoMomentFormatting.decimal1($0.pressureBar, unit: "bar") } ?? "—"
        let flowText: String
        let flowTitle: String
        if let sample {
            if let scaleFlow = sample.scaleFlowGramsPerSec {
                flowTitle = localized("液流", "Flow")
                flowText = ShotVideoMomentFormatting.decimal1(scaleFlow, unit: "g/s")
            } else {
                flowTitle = localized("泵流", "Flow")
                flowText = ShotVideoMomentFormatting.decimal1(sample.machineFlowMlPerSec, unit: "mL/s")
            }
        } else {
            flowTitle = localized("流速", "Flow")
            flowText = "—"
        }
        let weightText = sample?.weightGrams.map { ShotVideoMomentFormatting.decimal1($0, unit: "g") } ?? "—"

        return HStack(spacing: 8) {
            telemetryTile(
                title: localized("压力", "Pressure"),
                value: pressureText,
                accent: theme.pressure
            )
            telemetryTile(
                title: flowTitle,
                value: flowText,
                accent: theme.flow
            )
            telemetryTile(
                title: localized("液重", "Weight"),
                value: weightText,
                accent: theme.weight
            )
        }
    }

    private func telemetryTile(title: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
            Text(verbatim: value)
                .hoyiNumericReadout(.action, weightOverride: 700, rounded: false)
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
    }

    private var momentExcerptCard: some View {
        let toneColor = momentToneColor(currentMoment.tone)
        return HStack(alignment: .top, spacing: 10) {
            Capsule(style: .continuous)
                .fill(toneColor)
                .frame(width: 3.5)
                .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: ShotVideoMomentFormatting.secondsLabel(currentMoment.shotElapsedMs))
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .foregroundStyle(toneColor)
                    Text(currentMoment.title)
                        .hoyiTypography(.auxiliary, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
                if !currentMoment.excerpt.isEmpty {
                    Text(currentMoment.excerpt)
                        .hoyiTypography(.body, weightOverride: 400)
                        .foregroundStyle(theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius)
    }

    private var transportAndSpeedSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    hapticSelectionTick &+= 1
                    controller.step(deltaMs: -200)
                } label: {
                    Text(verbatim: "-0.2s")
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("moment_review_step_back")

                Button {
                    hapticSelectionTick &+= 1
                    controller.togglePlayPause()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(controller.isPlaying ? localized("暂停", "Pause") : localized("循环播放", "Loop Play"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("moment_review_play_pause")

                Button {
                    hapticSelectionTick &+= 1
                    controller.step(deltaMs: 200)
                } label: {
                    Text(verbatim: "+0.2s")
                        .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("moment_review_step_forward")
            }

            HStack(spacing: 8) {
                speedButton(rate: 0.25, label: "0.25×")
                speedButton(rate: 0.5, label: "0.5×")
                speedButton(rate: 1.0, label: "1×")
            }
        }
    }

    private func speedButton(rate: Float, label: String) -> some View {
        let isSelected = abs(controller.playbackRate - rate) < 0.05
        return Button {
            hapticSelectionTick &+= 1
            controller.setPlaybackRate(rate)
        } label: {
            Text(verbatim: label)
                .hoyiNumericReadout(.caption, weightOverride: 700, rounded: false)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(
            isSelected
                ? .hoyiTinted(shape: .rounded(theme.innerCellRadius))
                : .hoyiSubtle(shape: .rounded(theme.innerCellRadius))
        )
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("moment_review_speed_\(label)")
    }

    private var momentSwitcherSection: some View {
        let list = resolvedMoments
        return HStack(spacing: 8) {
            Button {
                guard selectedIndex > 0 else { return }
                hapticSelectionTick &+= 1
                selectedIndex -= 1
                controller.retargetLoop(centerVideoMs: list[selectedIndex].videoTimeMs)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                    Text(localized("上一瞬间", "Previous"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(selectedIndex <= 0)
            .accessibilityIdentifier("moment_review_prev_button")

            Button {
                guard selectedIndex + 1 < list.count else { return }
                hapticSelectionTick &+= 1
                selectedIndex += 1
                controller.retargetLoop(centerVideoMs: list[selectedIndex].videoTimeMs)
            } label: {
                HStack(spacing: 4) {
                    Text(localized("下一瞬间", "Next"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
            .disabled(selectedIndex + 1 >= list.count)
            .accessibilityIdentifier("moment_review_next_button")
        }
    }

    private func momentToneColor(_ tone: ShotReviewMomentTone) -> Color {
        switch tone {
        case .deviation:
            return theme.alarm
        case .highlight:
            return theme.success
        case .neutral:
            return theme.pressure
        }
    }
}

// MARK: - Looping Segment AVPlayer Controller (`±2.0s` Default `0.5×`)

@MainActor
@Observable
private final class ShotMomentLoopPlayerController {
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
    private(set) var playbackRate: Float = 0.5
    private(set) var currentVideoTimeMs: Int64 = 0
    private(set) var durationMs: Int64 = 0
    private(set) var loopStartMs: Int64 = 0
    private(set) var loopEndMs: Int64 = 4_000
    private(set) var naturalDisplaySize: CGSize? = nil

    @ObservationIgnored private let observerBox: ObserverCleanupBox
    @ObservationIgnored private var loadedURL: URL?
    @ObservationIgnored private var isWrappingLoop: Bool = false
    @ObservationIgnored private var seekGeneration: UInt64 = 0

    private static let halfWindowMs: Int64 = 2_000

    init() {
        let avPlayer = AVPlayer()
        avPlayer.isMuted = true
        avPlayer.actionAtItemEnd = .pause
        avPlayer.preventsDisplaySleepDuringVideoPlayback = false
        self.player = avPlayer
        self.observerBox = ObserverCleanupBox(player: avPlayer)
    }

    func load(url: URL, fallbackDurationMs: Int64, centerVideoMs: Int64) async {
        player.pause()
        isPlaying = false
        isWrappingLoop = false
        loadedURL = url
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

        guard loadedURL == url else { return }
        retargetLoop(centerVideoMs: centerVideoMs)
    }

    func retargetLoop(centerVideoMs: Int64) {
        let safeDuration = max(durationMs, centerVideoMs + 200)
        let clampedCenter = max(Int64(0), min(safeDuration, centerVideoMs))
        let start = max(Int64(0), clampedCenter - Self.halfWindowMs)
        let rawEnd = min(safeDuration, clampedCenter + Self.halfWindowMs)
        let end = rawEnd > start + 250 ? rawEnd : min(safeDuration, start + 4_000)

        loopStartMs = start
        loopEndMs = max(start + 250, end)

        let leadInStart = max(loopStartMs, clampedCenter - 800)
        seekAndPlay(videoTimeMs: leadInStart)
    }

    func togglePlayPause() {
        guard loadedURL != nil else { return }
        if isPlaying {
            pause()
        } else {
            if currentVideoTimeMs < loopStartMs || currentVideoTimeMs >= loopEndMs - 40 {
                seekAndPlay(videoTimeMs: loopStartMs)
            } else {
                isPlaying = true
                player.playImmediately(atRate: playbackRate)
            }
        }
    }

    func pause() {
        seekGeneration &+= 1
        isWrappingLoop = false
        player.pause()
        isPlaying = false
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = max(0.25, min(2.0, rate))
        if isPlaying {
            player.rate = playbackRate
        }
    }

    func step(deltaMs: Int64) {
        let upper = max(durationMs, loopEndMs)
        let target = max(Int64(0), min(upper, currentVideoTimeMs + deltaMs))
        seekPrecise(videoTimeMs: target)
    }

    func seekPrecise(videoTimeMs: Int64) {
        guard loadedURL != nil else { return }
        pause()
        let upper = max(durationMs, loopEndMs)
        let clamped = max(Int64(0), min(upper, videoTimeMs))
        currentVideoTimeMs = clamped
        let cmTime = CMTime(value: clamped, timescale: 1_000)
        let tol = CMTime(value: 20, timescale: 1_000)
        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol)
    }

    func teardown() {
        seekGeneration &+= 1
        player.pause()
        isPlaying = false
        isWrappingLoop = false
        loadedURL = nil
        observerBox.clear()
        player.replaceCurrentItem(with: nil)
    }

    private func seekAndPlay(videoTimeMs: Int64) {
        guard loadedURL != nil else { return }
        seekGeneration &+= 1
        let expectedGeneration = seekGeneration
        isWrappingLoop = true
        let upper = max(durationMs, loopEndMs)
        let clamped = max(Int64(0), min(upper, videoTimeMs))
        currentVideoTimeMs = clamped
        let cmTime = CMTime(value: clamped, timescale: 1_000)
        let tol = CMTime(value: 25, timescale: 1_000)
        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      self.loadedURL != nil,
                      self.seekGeneration == expectedGeneration else { return }
                self.isWrappingLoop = false
                self.isPlaying = true
                self.player.playImmediately(atRate: self.playbackRate)
            }
        }
    }

    private func installObservers(for item: AVPlayerItem) {
        let interval = CMTime(value: 1, timescale: 30)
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
                guard let self, self.isPlaying else { return }
                self.seekAndPlay(videoTimeMs: self.loopStartMs)
            }
        }
        observerBox.store(timeToken: timeToken, endToken: endToken)
    }

    private func handlePeriodicTime(_ cmTime: CMTime) {
        guard isPlaying, !isWrappingLoop else { return }
        let seconds = CMTimeGetSeconds(cmTime)
        guard seconds.isFinite, seconds >= 0 else { return }
        let ms = Int64((seconds * 1_000.0).rounded())
        currentVideoTimeMs = ms
        if ms >= loopEndMs - 30 {
            seekAndPlay(videoTimeMs: loopStartMs)
        }
    }
}

// MARK: - Live Telemetry Interpolation (Respects Beverage Segment Boundaries)

private struct ShotInterpolatedTelemetrySample: Sendable {
    let pressureBar: Double
    let machineFlowMlPerSec: Double
    let scaleFlowGramsPerSec: Double?
    let weightGrams: Double?
}

private enum ShotTelemetryInterpolator {
    static func sample(atElapsedMs elapsedMs: Int64, in points: [ShotPoint]) -> ShotInterpolatedTelemetrySample? {
        guard !points.isEmpty else { return nil }
        if elapsedMs <= points[0].elapsedMs {
            return makeSample(from: points[0])
        }
        if let last = points.last, elapsedMs >= last.elapsedMs {
            return makeSample(from: last)
        }

        // Binary search for first point with `elapsedMs >= target`.
        var low = 0
        var high = points.count - 1
        while low < high {
            let mid = low + (high - low) / 2
            if points[mid].elapsedMs < elapsedMs {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let right = points[low]
        guard low > 0 else { return makeSample(from: right) }
        let left = points[low - 1]
        let span = Double(right.elapsedMs - left.elapsedMs)
        guard span > 0 else { return makeSample(from: right) }

        let t = max(0.0, min(1.0, Double(elapsedMs - left.elapsedMs) / span))
        let pressureBar = lerp(Double(left.pressureTenthsBar) / 10.0, Double(right.pressureTenthsBar) / 10.0, t)
        let machineFlow = lerp(
            Double(left.machineFlowTenthsMlPerSecond) / 10.0,
            Double(right.machineFlowTenthsMlPerSecond) / 10.0,
            t
        )

        let scaleFlow: Double?
        if let lf = left.scaleFlowHundredths, let rf = right.scaleFlowHundredths {
            scaleFlow = lerp(Double(lf) / 100.0, Double(rf) / 100.0, t)
        } else {
            let nearer = t < 0.5 ? left : right
            scaleFlow = nearer.scaleFlowHundredths.map { Double($0) / 100.0 }
        }

        // Strictly never interpolate `beverageHundredthsGram` across distinct `beverageSegmentId` values.
        let weightGrams: Double?
        if let lb = left.beverageHundredthsGram,
           let rb = right.beverageHundredthsGram,
           left.beverageSegmentId == right.beverageSegmentId {
            weightGrams = lerp(Double(lb) / 100.0, Double(rb) / 100.0, t)
        } else if let lb = left.beverageHundredthsGram, t < 0.5 {
            weightGrams = Double(lb) / 100.0
        } else if let rb = right.beverageHundredthsGram, t >= 0.5 {
            weightGrams = Double(rb) / 100.0
        } else if let lw = left.weightHundredthsGram, let rw = right.weightHundredthsGram {
            weightGrams = lerp(Double(lw) / 100.0, Double(rw) / 100.0, t)
        } else {
            let nearer = t < 0.5 ? left : right
            let raw = nearer.beverageHundredthsGram ?? nearer.weightHundredthsGram
            weightGrams = raw.map { Double($0) / 100.0 }
        }

        return ShotInterpolatedTelemetrySample(
            pressureBar: pressureBar,
            machineFlowMlPerSec: machineFlow,
            scaleFlowGramsPerSec: scaleFlow,
            weightGrams: weightGrams
        )
    }

    private static func makeSample(from point: ShotPoint) -> ShotInterpolatedTelemetrySample {
        ShotInterpolatedTelemetrySample(
            pressureBar: Double(point.pressureTenthsBar) / 10.0,
            machineFlowMlPerSec: Double(point.machineFlowTenthsMlPerSecond) / 10.0,
            scaleFlowGramsPerSec: point.scaleFlowHundredths.map { Double($0) / 100.0 },
            weightGrams: (point.beverageHundredthsGram ?? point.weightHundredthsGram).map { Double($0) / 100.0 }
        )
    }

    private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        a + (b - a) * t
    }
}

// MARK: - 3. Full-Screen Zoomable Image Preview Lightbox

/// Identifiable payload for full-screen pinch-zoom preview of AI attachments & 3×3 keyframe sheets.
struct AiImagePreviewLightboxItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let subtitle: String?
    let imageData: Data
    let shotId: String?

    init(
        id: String,
        title: String,
        subtitle: String? = nil,
        imageData: Data,
        shotId: String? = nil
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.imageData = imageData
        self.shotId = shotId
    }
}

/// Full-screen dark lightbox with native `1×..4×` pinch-to-zoom, double-tap zoom/reset,
/// pan while zoomed, Save to Photos, Share, and optional "跳转原视频" jump action.
struct AiImagePreviewLightboxView: View {
    let item: AiImagePreviewLightboxItem
    let isChinese: Bool
    let onOpenShotVideo: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    @State private var isSavingToPhotos: Bool = false
    @State private var feedbackMessage: String? = nil
    @State private var feedbackIsError: Bool = false
    @State private var hapticSuccessTick: Int = 0

    init(
        item: AiImagePreviewLightboxItem,
        isChinese: Bool,
        onOpenShotVideo: (() -> Void)? = nil
    ) {
        self.item = item
        self.isChinese = isChinese
        self.onOpenShotVideo = onOpenShotVideo
    }

    private func localized(_ zh: String, _ en: String) -> String {
        isChinese ? zh : en
    }

    private var isPNGData: Bool {
        item.imageData.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    private var safeExportFilename: String {
        let ext = isPNGData ? "png" : "jpg"
        let base = item.title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let stem = base.isEmpty ? "openhoyi-image" : String(base.prefix(40))
        return "\(stem).\(ext)"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            #if canImport(UIKit)
            if let uiImage = UIImage(data: item.imageData) {
                LightboxZoomableImageView(image: uiImage)
                    .ignoresSafeArea()
                    .hoyiTypeBoundary()
            } else {
                unreadablePlaceholder
            }
            #else
            unreadablePlaceholder
            #endif

            VStack(spacing: 0) {
                topBar
                    .hoyiTypeBoundary()

                Spacer(minLength: 0)

                if let feedbackMessage, !feedbackMessage.isEmpty {
                    Text(feedbackMessage)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            Capsule(style: .continuous)
                                .fill(feedbackIsError ? Color.orange.opacity(0.88) : Color.green.opacity(0.82))
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }

                bottomActionBar
                    .hoyiTypeBoundary()
            }
        }
        .preferredColorScheme(.dark)
        .hoyiTypeBoundary()
        .hoyiHaptic(.success, trigger: hapticSuccessTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai_image_preview_lightbox")
    }

    private var unreadablePlaceholder: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.exclamationmark")
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.65))
            Text(localized("无法加载图片预览", "Unable to load image preview"))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.8))
        }
    }

    private var topBar: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.74))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(localized("关闭预览", "Close Preview"))
            .accessibilityIdentifier("ai_lightbox_close_button")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.78), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .top)
        )
    }

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            Button {
                Task { await saveImageToPhotos() }
            } label: {
                HStack(spacing: 6) {
                    if isSavingToPhotos {
                        ProgressView()
                            .tint(Color.white)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 14, weight: .semibold))
                    }
                    Text(localized("存相册", "Save"))
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 48)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.16)))
            }
            .buttonStyle(.plain)
            .disabled(isSavingToPhotos)
            .accessibilityIdentifier("ai_lightbox_save_button")

            shareButton

            if let onOpenShotVideo {
                Button {
                    dismiss()
                    onOpenShotVideo()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 14, weight: .semibold))
                        Text(localized("跳转原视频", "Shot Video"))
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.88)))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("ai_lightbox_open_video_button")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 16)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.82)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    @ViewBuilder
    private var shareButton: some View {
        let labelView = HStack(spacing: 6) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 14, weight: .semibold))
            Text(localized("分享", "Share"))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(Color.white)
        .frame(maxWidth: .infinity)
        .frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.16)))

        #if canImport(UIKit)
        let previewImage = UIImage(data: item.imageData).map { Image(uiImage: $0) } ?? Image(systemName: "photo")
        #else
        let previewImage = Image(systemName: "photo")
        #endif

        if isPNGData {
            ShareLink(
                item: LightboxShareablePNG(data: item.imageData, filename: safeExportFilename),
                preview: SharePreview(item.title, image: previewImage)
            ) {
                labelView
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ai_lightbox_share_button")
        } else {
            ShareLink(
                item: LightboxShareableJPEG(data: item.imageData, filename: safeExportFilename),
                preview: SharePreview(item.title, image: previewImage)
            ) {
                labelView
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("ai_lightbox_share_button")
        }
    }

    private func saveImageToPhotos() async {
        guard !isSavingToPhotos else { return }
        isSavingToPhotos = true
        defer { isSavingToPhotos = false }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        switch status {
        case .authorized, .limited:
            do {
                let rawData = item.imageData
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: rawData, options: nil)
                }
                hapticSuccessTick &+= 1
                feedbackMessage = localized("图片已保存到系统相册", "Image saved to Photos")
                feedbackIsError = false
            } catch {
                feedbackMessage = localized(
                    "保存相册失败：\(error.localizedDescription)",
                    "Could not save to Photos: \(error.localizedDescription)"
                )
                feedbackIsError = true
            }
        case .denied, .restricted:
            feedbackMessage = localized(
                "未获得相册写入权限，请在系统设置中允许 OpenHOYI 添加照片。",
                "Photo Library write access is denied. Allow Add Photos Only in Settings."
            )
            feedbackIsError = true
        case .notDetermined:
            feedbackMessage = localized("尚未确认相册权限，请重试。", "Photo Library permission not granted yet.")
            feedbackIsError = true
        @unknown default:
            feedbackMessage = localized("当前无法保存到相册。", "Unable to save to Photos.")
            feedbackIsError = true
        }
    }
}

// MARK: - Zero-Temp-File Shareable Image Representations

private struct LightboxShareableJPEG: Transferable, Sendable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .jpeg) { item in
            item.data
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}

private struct LightboxShareablePNG: Transferable, Sendable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { item in
            item.data
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}

// MARK: - Native UIKit Pinch-to-Zoom + Double-Tap + Momentum Pan ScrollView

#if canImport(UIKit)
private struct LightboxZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ZoomableImageContainerView {
        let view = ZoomableImageContainerView()
        view.scrollView.delegate = context.coordinator
        context.coordinator.container = view
        view.setImage(image)

        let doubleTap = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleDoubleTap(_:))
        )
        doubleTap.numberOfTapsRequired = 2
        view.scrollView.addGestureRecognizer(doubleTap)
        return view
    }

    func updateUIView(_ uiView: ZoomableImageContainerView, context: Context) {
        if uiView.imageView.image !== image {
            uiView.setImage(image)
        }
    }

    final class ZoomableImageContainerView: UIView {
        let scrollView = UIScrollView()
        let imageView = UIImageView()
        private var lastBoundsSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .black

            scrollView.backgroundColor = .black
            scrollView.minimumZoomScale = 1.0
            scrollView.maximumZoomScale = 4.0
            scrollView.bouncesZoom = true
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.contentInsetAdjustmentBehavior = .never
            addSubview(scrollView)

            imageView.contentMode = .scaleAspectFit
            imageView.isUserInteractionEnabled = false
            scrollView.addSubview(imageView)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func setImage(_ image: UIImage) {
            imageView.image = image
            scrollView.zoomScale = 1.0
            layoutImageToFit(force: true)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            scrollView.frame = bounds
            if bounds.size != lastBoundsSize {
                lastBoundsSize = bounds.size
                layoutImageToFit(force: false)
            } else {
                centerImageView()
            }
        }

        func layoutImageToFit(force: Bool) {
            guard bounds.width > 0, bounds.height > 0 else { return }
            if force || scrollView.zoomScale != 1.0 {
                scrollView.setZoomScale(1.0, animated: false)
            }
            let imageSize = imageView.image?.size ?? bounds.size
            guard imageSize.width > 0, imageSize.height > 0 else {
                imageView.transform = .identity
                imageView.frame = bounds
                scrollView.contentSize = bounds.size
                return
            }

            let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let fittedSize = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
            imageView.transform = .identity
            imageView.frame = CGRect(origin: .zero, size: fittedSize)
            scrollView.contentSize = fittedSize
            centerImageView()
        }

        func centerImageView() {
            let offsetX = max(0, (scrollView.bounds.width - scrollView.contentSize.width) * 0.5)
            let offsetY = max(0, (scrollView.bounds.height - scrollView.contentSize.height) * 0.5)
            imageView.center = CGPoint(
                x: scrollView.contentSize.width * 0.5 + offsetX,
                y: scrollView.contentSize.height * 0.5 + offsetY
            )
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIScrollViewDelegate {
        weak var container: ZoomableImageContainerView?

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            container?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            container?.centerImageView()
        }

        @objc
        func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let container else { return }
            let scrollView = container.scrollView
            if scrollView.zoomScale > 1.05 {
                scrollView.setZoomScale(1.0, animated: true)
            } else {
                let targetScale: CGFloat = 2.5
                let tapPoint = gesture.location(in: container.imageView)
                let size = CGSize(
                    width: scrollView.bounds.width / targetScale,
                    height: scrollView.bounds.height / targetScale
                )
                let origin = CGPoint(
                    x: tapPoint.x - size.width * 0.5,
                    y: tapPoint.y - size.height * 0.5
                )
                scrollView.zoom(to: CGRect(origin: origin, size: size), animated: true)
            }
        }
    }
}
#endif

// MARK: - Formatting Helpers

enum ShotVideoMomentFormatting {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func secondsLabel(_ ms: Int64) -> String {
        let clamped = max(0, ms)
        return String(format: "%.1fs", locale: posixLocale, Double(clamped) / 1_000.0)
    }

    static func speedLabel(_ rate: Float) -> String {
        if abs(rate - 0.25) < 0.05 { return "0.25×" }
        if abs(rate - 0.5) < 0.05 { return "0.5×" }
        if abs(rate - 1.0) < 0.05 { return "1×" }
        return String(format: "%.2g×", locale: posixLocale, rate)
    }

    static func decimal1(_ value: Double, unit: String) -> String {
        String(format: "%.1f %@", locale: posixLocale, value, unit)
    }
}
