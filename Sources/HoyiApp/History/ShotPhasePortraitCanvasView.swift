import HoyiData
import HoyiPresentation
import SwiftUI

/// Reusable Pressure–Flow (`P–Q`) phase portrait canvas supporting both:
/// - **Single-shot mode** (`referenceProjection == nil`): 4-band stage-colored trajectory
///   (`theme.stageColors`), thicker inside the effective extraction zone and softer outside,
///   start marker, subtle flow direction chevrons, and `theme.alarm` diamond markers on
///   transient channeling spikes (`isChannelSpike`).
/// - **Dual-shot A/B overlay mode** (`referenceProjection != nil`): Shot B dashed `theme.weight`
///   underneath Shot A solid `theme.pressure`, with a synced connector line between matching
///   timestamps when scrubbed.
///
/// Interactive scrubbing strictly uses UIKit-backed `HorizontalChartScrubOverlay` (never SwiftUI
/// `DragGesture`) so vertical `ScrollView` scrolling yields on touch frame 1, and maintains a
/// strict zero-feedback-loop handshake with `externalCursorElapsedMs`.
struct ShotPhasePortraitCanvasView: View {
    let projection: ShotPhasePortraitProjection
    var referenceProjection: ShotPhasePortraitProjection? = nil
    var primaryLabel: String? = nil
    var referenceLabel: String? = nil
    var height: CGFloat = 230
    var photoWallpaper: Bool = false
    var externalCursorElapsedMs: Int64? = nil
    var onScrubElapsedMsChanged: ((Int64?) -> Void)? = nil
    var accessibilityContainerId: String = "history_pq_canvas_card"

    @State private var userScrubElapsedMs: Int64? = nil
    @State private var isUserActivelyScrubbing: Bool = false
    @State private var scrubHapticTrigger: Int = 0
    @State private var actionHapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    init(
        projection: ShotPhasePortraitProjection,
        referenceProjection: ShotPhasePortraitProjection? = nil,
        primaryLabel: String? = nil,
        referenceLabel: String? = nil,
        height: CGFloat = 230,
        photoWallpaper: Bool = false,
        externalCursorElapsedMs: Int64? = nil,
        onScrubElapsedMsChanged: ((Int64?) -> Void)? = nil,
        accessibilityContainerId: String = "history_pq_canvas_card"
    ) {
        self.projection = projection
        self.referenceProjection = referenceProjection
        self.primaryLabel = primaryLabel
        self.referenceLabel = referenceLabel
        self.height = height
        self.photoWallpaper = photoWallpaper
        self.externalCursorElapsedMs = externalCursorElapsedMs
        self.onScrubElapsedMsChanged = onScrubElapsedMsChanged
        self.accessibilityContainerId = accessibilityContainerId
    }

    private struct ProjectionIdentity: Equatable {
        let primaryCount: Int
        let primaryStartMs: Int64
        let primaryEndMs: Int64
        let referenceCount: Int
        let referenceStartMs: Int64
        let referenceEndMs: Int64
    }

    private var projectionIdentity: ProjectionIdentity {
        ProjectionIdentity(
            primaryCount: projection.points.count,
            primaryStartMs: projection.timeStartMs,
            primaryEndMs: projection.timeEndMs,
            referenceCount: referenceProjection?.points.count ?? 0,
            referenceStartMs: referenceProjection?.timeStartMs ?? 0,
            referenceEndMs: referenceProjection?.timeEndMs ?? 0
        )
    }

    private var isDualMode: Bool {
        referenceProjection != nil
    }

    private var hasRenderablePoints: Bool {
        !projection.isEmpty || !(referenceProjection?.isEmpty ?? true)
    }

    private var effectiveMaxFlowAxis: Double {
        let base = max(projection.maxFlowAxis, ShotPhasePortraitProjection.minimumMaxFlowAxisMlPerSec)
        guard let ref = referenceProjection else { return base }
        return max(base, ref.maxFlowAxis)
    }

    private var effectiveMaxPressureAxis: Double {
        let base = max(projection.maxPressureAxis, 1.0)
        guard let ref = referenceProjection else { return base }
        return max(base, ref.maxPressureAxis)
    }

    private var effectiveIsoResistanceRays: [ShotPhasePortraitProjection.IsoResistanceRay] {
        if referenceProjection == nil {
            return projection.isoResistanceRays
        }
        let maxFlow = effectiveMaxFlowAxis
        let maxPressure = effectiveMaxPressureAxis
        return projection.isoResistanceRays.compactMap { ray in
            let r = ray.resistanceBarPerMlS
            guard r.isFinite, r > 0 else { return nil }
            let endFlow = min(maxFlow, maxPressure / r)
            let endPressure = min(maxPressure, r * endFlow)
            guard endFlow.isFinite, endPressure.isFinite else { return nil }
            return ShotPhasePortraitProjection.IsoResistanceRay(
                resistanceBarPerMlS: r,
                endFlowMlPerSec: endFlow,
                endPressureBar: endPressure
            )
        }
    }

    private var combinedTimeRange: (startMs: Int64, endMs: Int64) {
        if !projection.isEmpty, let ref = referenceProjection, !ref.isEmpty {
            return (
                min(projection.timeStartMs, ref.timeStartMs),
                max(projection.timeEndMs, ref.timeEndMs)
            )
        }
        if !projection.isEmpty {
            return (projection.timeStartMs, projection.timeEndMs)
        }
        if let ref = referenceProjection, !ref.isEmpty {
            return (ref.timeStartMs, ref.timeEndMs)
        }
        return (0, 0)
    }

    private var activeElapsedMs: Int64? {
        userScrubElapsedMs ?? externalCursorElapsedMs
    }

    private var activePrimaryPoint: PhasePortraitPoint? {
        guard let elapsedMs = activeElapsedMs,
              let idx = projection.nearestIndex(forElapsedMs: elapsedMs),
              projection.points.indices.contains(idx) else {
            return nil
        }
        return projection.points[idx]
    }

    private var activeReferencePoint: PhasePortraitPoint? {
        guard let ref = referenceProjection,
              let elapsedMs = activeElapsedMs,
              let idx = ref.nearestIndex(forElapsedMs: elapsedMs),
              ref.points.indices.contains(idx) else {
            return nil
        }
        return ref.points[idx]
    }

    private var activeNormalizedProgress: Double? {
        guard let elapsedMs = activeElapsedMs else { return nil }
        let range = combinedTimeRange
        guard range.endMs > range.startMs else { return 0.0 }
        let raw = Double(elapsedMs - range.startMs) / Double(range.endMs - range.startMs)
        guard raw.isFinite else { return 0.0 }
        return min(max(raw, 0.0), 1.0)
    }

    private var waterFlowColor: Color {
        ChartThemeTokens.liveMetricColor(for: .waterFlow, appearance: theme.appearance).color
    }

    private var resolvedPrimaryLabel: String {
        if let primaryLabel, !primaryLabel.isEmpty {
            return primaryLabel
        }
        return "A"
    }

    private var resolvedReferenceLabel: String {
        if let referenceLabel, !referenceLabel.isEmpty {
            return referenceLabel
        }
        return "B"
    }

    private var hasAnyChannelSpike: Bool {
        !projection.channelSpikeIndices.isEmpty
            || !(referenceProjection?.channelSpikeIndices.isEmpty ?? true)
    }

    var body: some View {
        let chartTokens = ChartThemeTokens.resolve(theme.appearance)
        let timeRange = combinedTimeRange

        VStack(alignment: .leading, spacing: 8) {
            PhasePortraitHeaderBar(
                isDualMode: isDualMode,
                primaryLabel: resolvedPrimaryLabel,
                referenceLabel: resolvedReferenceLabel,
                hasChannelSpikes: hasAnyChannelSpike
            )
            .hoyiTypeBoundary()

            if hasRenderablePoints {
                PhasePortraitPlotCanvas(
                    projection: projection,
                    referenceProjection: referenceProjection,
                    isoRays: effectiveIsoResistanceRays,
                    maxFlowAxis: effectiveMaxFlowAxis,
                    maxPressureAxis: effectiveMaxPressureAxis,
                    activePrimaryPoint: activePrimaryPoint,
                    activeReferencePoint: activeReferencePoint,
                    waterFlowColor: waterFlowColor,
                    chartTokens: chartTokens,
                    height: height,
                    photoWallpaper: photoWallpaper,
                    onScrubNormalizedX: { normalizedX in
                        handleUserScrub(normalizedX: normalizedX)
                    },
                    onScrubEnd: {
                        isUserActivelyScrubbing = false
                    }
                )
                .hoyiTypeBoundary()

                PhasePortraitScrubTimelineBar(
                    timeStartMs: timeRange.startMs,
                    timeEndMs: timeRange.endMs,
                    activeElapsedMs: activeElapsedMs,
                    activeNormalizedX: activeNormalizedProgress,
                    isDualMode: isDualMode,
                    stageBand: activePrimaryPoint?.stageBand ?? 0,
                    photoWallpaper: photoWallpaper,
                    onScrubNormalizedX: { normalizedX in
                        handleUserScrub(normalizedX: normalizedX)
                    },
                    onScrubEnd: {
                        isUserActivelyScrubbing = false
                    },
                    onClear: {
                        userScrubElapsedMs = nil
                        isUserActivelyScrubbing = false
                        onScrubElapsedMsChanged?(nil)
                        actionHapticTrigger &+= 1
                    }
                )
                .hoyiTypeBoundary()

                PhasePortraitReadoutPanel(
                    isDualMode: isDualMode,
                    primaryLabel: resolvedPrimaryLabel,
                    referenceLabel: resolvedReferenceLabel,
                    primaryPoint: activePrimaryPoint,
                    referencePoint: activeReferencePoint,
                    waterFlowColor: waterFlowColor,
                    photoWallpaper: photoWallpaper
                )
                .hoyiTypeBoundary()
            } else {
                PhasePortraitEmptyStateView(photoWallpaper: photoWallpaper)
                    .hoyiTypeBoundary()
            }
        }
        .onChange(of: projectionIdentity) { _, _ in
            if userScrubElapsedMs != nil {
                userScrubElapsedMs = nil
            }
            isUserActivelyScrubbing = false
        }
        .onChange(of: externalCursorElapsedMs) { oldCursor, newCursor in
            // Yield stationary user cursor to external playback / comparison sync without firing onScrubElapsedMsChanged.
            guard !isUserActivelyScrubbing else { return }
            if newCursor != nil && userScrubElapsedMs != nil {
                userScrubElapsedMs = nil
            } else if oldCursor != nil && newCursor == nil && userScrubElapsedMs != nil {
                userScrubElapsedMs = nil
            }
        }
        .onDisappear {
            userScrubElapsedMs = nil
            isUserActivelyScrubbing = false
        }
        .hoyiHaptic(.selection, trigger: scrubHapticTrigger)
        .hoyiHaptic(.selection, trigger: actionHapticTrigger)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(accessibilityContainerId)
        .hoyiTypeBoundary()
    }

    private func handleUserScrub(normalizedX: Double) {
        guard normalizedX.isFinite else { return }
        let clamped = min(max(normalizedX, 0.0), 1.0)
        isUserActivelyScrubbing = true

        let resolvedElapsedMs: Int64?
        if let ref = referenceProjection {
            let range = combinedTimeRange
            let span = max(0, range.endMs - range.startMs)
            let rawMs = range.startMs + Int64((Double(span) * clamped).rounded())
            if !projection.isEmpty && rawMs <= projection.timeEndMs,
               let idx = projection.nearestIndex(forElapsedMs: rawMs) {
                resolvedElapsedMs = projection.points[idx].elapsedMs
            } else if !ref.isEmpty, let idx = ref.nearestIndex(forElapsedMs: rawMs) {
                resolvedElapsedMs = ref.points[idx].elapsedMs
            } else if let idx = projection.nearestIndex(forElapsedMs: rawMs) {
                resolvedElapsedMs = projection.points[idx].elapsedMs
            } else {
                resolvedElapsedMs = nil
            }
        } else if let idx = projection.nearestIndex(forNormalizedX: clamped),
                  projection.points.indices.contains(idx) {
            resolvedElapsedMs = projection.points[idx].elapsedMs
        } else {
            resolvedElapsedMs = nil
        }

        guard let targetMs = resolvedElapsedMs else { return }
        if userScrubElapsedMs != targetMs {
            userScrubElapsedMs = targetMs
            scrubHapticTrigger &+= 1
            onScrubElapsedMsChanged?(targetMs)
        }
    }
}

// MARK: - Header Legend

private struct PhasePortraitHeaderBar: View {
    let isDualMode: Bool
    let primaryLabel: String
    let referenceLabel: String
    let hasChannelSpikes: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.primary)
                Text(strings.bi("P–Q 相平面", "P–Q Phase Portrait"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
            }

            Spacer(minLength: 4)

            if isDualMode {
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(theme.pressure)
                            .frame(width: 12, height: 2.5)
                        Text(verbatim: primaryLabel)
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                    }
                    HStack(spacing: 4) {
                        PhaseDashedStrokeSwatch(color: theme.weight)
                            .frame(width: 12, height: 3)
                        Text(verbatim: referenceLabel)
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .lineLimit(1)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    HStack(spacing: 3) {
                        ForEach(0..<min(4, theme.stageColors.count), id: \.self) { idx in
                            Circle()
                                .fill(theme.stageColors[idx])
                                .frame(width: 6, height: 6)
                        }
                        Text(strings.bi("阶段", "Stages"))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }

                    Text(strings.bi("等阻力 R", "Iso-R"))
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)

                    if hasChannelSpikes {
                        HStack(spacing: 3) {
                            Rectangle()
                                .fill(theme.alarm)
                                .frame(width: 6, height: 6)
                                .rotationEffect(.degrees(45))
                            Text(strings.bi("尖峰", "Spike"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.alarm)
                        }
                    }
                }
            }
        }
    }
}

private struct PhaseDashedStrokeSwatch: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            var path = Path()
            let midY = size.height * 0.5
            path.move(to: CGPoint(x: 0, y: midY))
            path.addLine(to: CGPoint(x: size.width, y: midY))
            context.stroke(
                path,
                with: .color(color),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [3.5, 2.5])
            )
        }
    }
}

// MARK: - Main P–Q Canvas + UIKit Horizontal Scrub Overlay

private struct PhasePortraitPlotCanvas: View {
    private static let posix = Locale(identifier: "en_US_POSIX")

    let projection: ShotPhasePortraitProjection
    let referenceProjection: ShotPhasePortraitProjection?
    let isoRays: [ShotPhasePortraitProjection.IsoResistanceRay]
    let maxFlowAxis: Double
    let maxPressureAxis: Double
    let activePrimaryPoint: PhasePortraitPoint?
    let activeReferencePoint: PhasePortraitPoint?
    let waterFlowColor: Color
    let chartTokens: ChartThemeTokens
    let height: CGFloat
    let photoWallpaper: Bool
    let onScrubNormalizedX: (Double) -> Void
    let onScrubEnd: () -> Void

    @Environment(\.hoyiTheme) private var theme

    private let plotLeft: CGFloat = 38
    private let plotRight: CGFloat = 16
    private let plotTop: CGFloat = 20
    private let plotBottom: CGFloat = 24

    var body: some View {
        let isDualMode = referenceProjection != nil
        let canvasFill = photoWallpaper
            ? chartTokens.livePlotCanvas.color.opacity(0.92)
            : chartTokens.livePlotCanvas.color
        let stageColors = theme.stageColors
        let pressureColor = theme.pressure
        let weightColor = theme.weight
        let alarmColor = theme.alarm
        let inkColor = theme.ink
        let mutedColor = theme.muted
        let gridMajor = chartTokens.embeddedGridMajor.color
        let axisStroke = chartTokens.embeddedAxisStroke.color

        ZStack(alignment: .topLeading) {
            Canvas(rendersAsynchronously: true) { context, size in
                let plot = CGRect(
                    x: plotLeft,
                    y: plotTop,
                    width: max(size.width - plotLeft - plotRight, 1),
                    height: max(size.height - plotTop - plotBottom, 1)
                )

                // 1. Background grid & axes
                drawGridAndAxes(
                    context: &context,
                    plot: plot,
                    gridColor: gridMajor,
                    axisColor: axisStroke,
                    pressureColor: pressureColor,
                    flowColor: waterFlowColor,
                    mutedColor: mutedColor
                )

                // 2. Faint dashed iso-resistance guide rays (R = 2, 4, 6, 10)
                drawIsoResistanceRays(
                    context: &context,
                    plot: plot,
                    rayColor: axisStroke.opacity(theme.isDark ? 0.42 : 0.34),
                    labelColor: mutedColor.opacity(0.88)
                )

                // 3. Trajectories
                if let ref = referenceProjection {
                    drawMonochromeTrajectory(
                        points: ref.points,
                        color: weightColor,
                        dashed: true,
                        plot: plot,
                        context: &context
                    )
                    drawMonochromeTrajectory(
                        points: projection.points,
                        color: pressureColor,
                        dashed: false,
                        plot: plot,
                        context: &context
                    )
                    if let startB = ref.points.first {
                        drawStartMarker(
                            point: startB,
                            color: weightColor,
                            canvasBg: canvasFill,
                            plot: plot,
                            context: &context
                        )
                    }
                    if let startA = projection.points.first {
                        drawStartMarker(
                            point: startA,
                            color: pressureColor,
                            canvasBg: canvasFill,
                            plot: plot,
                            context: &context
                        )
                    }
                    drawSpikeDiamonds(
                        points: ref.points,
                        color: alarmColor,
                        filled: false,
                        canvasBg: canvasFill,
                        plot: plot,
                        context: &context
                    )
                    drawSpikeDiamonds(
                        points: projection.points,
                        color: alarmColor,
                        filled: true,
                        canvasBg: canvasFill,
                        plot: plot,
                        context: &context
                    )
                } else {
                    drawStageColoredTrajectory(
                        points: projection.points,
                        stageColors: stageColors,
                        fallbackColor: pressureColor,
                        plot: plot,
                        context: &context
                    )
                    drawDirectionChevrons(
                        points: projection.points,
                        stageColors: stageColors,
                        fallbackColor: pressureColor,
                        plot: plot,
                        context: &context
                    )
                    if let startPt = projection.points.first {
                        let startColor = resolvedStageColor(
                            band: startPt.stageBand,
                            stageColors: stageColors,
                            fallback: pressureColor
                        )
                        drawStartMarker(
                            point: startPt,
                            color: startColor,
                            canvasBg: canvasFill,
                            plot: plot,
                            context: &context
                        )
                    }
                    drawSpikeDiamonds(
                        points: projection.points,
                        color: alarmColor,
                        filled: true,
                        canvasBg: canvasFill,
                        plot: plot,
                        context: &context
                    )
                }

                // 4. Active scrub / synced external cursor
                if isDualMode {
                    drawDualActiveCursor(
                        primary: activePrimaryPoint,
                        reference: activeReferencePoint,
                        primaryColor: pressureColor,
                        referenceColor: weightColor,
                        connectorColor: inkColor,
                        canvasBg: canvasFill,
                        plot: plot,
                        context: &context
                    )
                } else if let pt = activePrimaryPoint {
                    let dotColor = pt.isChannelSpike
                        ? alarmColor
                        : resolvedStageColor(band: pt.stageBand, stageColors: stageColors, fallback: pressureColor)
                    drawSingleActiveCursor(
                        point: pt,
                        color: dotColor,
                        guideColor: inkColor.opacity(0.32),
                        canvasBg: canvasFill,
                        plot: plot,
                        context: &context
                    )
                }
            }
            .allowsHitTesting(false)

            // UIKit horizontal-only pan overlay so vertical ScrollView scrolling yields on frame 1.
            GeometryReader { geo in
                let minX = plotLeft
                let width = max(geo.size.width - plotLeft - plotRight, 1)
                HorizontalChartScrubOverlay(
                    onDragX: { locationX in
                        let normalized = Double((locationX - minX) / width)
                        onScrubNormalizedX(min(max(normalized, 0.0), 1.0))
                    },
                    onEnd: onScrubEnd
                )
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                .fill(canvasFill)
        )
        .overlay {
            if let frameHex = chartTokens.livePlotFrame {
                RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                    .strokeBorder(frameHex.color, lineWidth: 0.75)
            } else {
                RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous)
                    .strokeBorder(theme.cardBorderStroke, lineWidth: 0.5)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.groupedCardRadius, style: .continuous))
    }

    // MARK: - Coordinate Mapping

    private func xForFlow(_ flow: Double, in plot: CGRect) -> CGFloat {
        let clamped = min(max(flow.isFinite ? flow : 0.0, 0.0), maxFlowAxis)
        return plot.minX + plot.width * CGFloat(clamped / max(maxFlowAxis, 1e-6))
    }

    private func yForPressure(_ pressure: Double, in plot: CGRect) -> CGFloat {
        let clamped = min(max(pressure.isFinite ? pressure : 0.0, 0.0), maxPressureAxis)
        return plot.maxY - plot.height * CGFloat(clamped / max(maxPressureAxis, 1e-6))
    }

    private func plotPoint(for sample: PhasePortraitPoint, in plot: CGRect) -> CGPoint {
        CGPoint(
            x: xForFlow(sample.smoothedWaterFlowMlPerSec, in: plot),
            y: yForPressure(sample.smoothedPressureBar, in: plot)
        )
    }

    private func resolvedStageColor(band: Int, stageColors: [Color], fallback: Color) -> Color {
        guard !stageColors.isEmpty else { return fallback }
        return stageColors[abs(band) % stageColors.count]
    }

    // MARK: - Drawing Primitives

    private func drawGridAndAxes(
        context: inout GraphicsContext,
        plot: CGRect,
        gridColor: Color,
        axisColor: Color,
        pressureColor: Color,
        flowColor: Color,
        mutedColor: Color
    ) {
        let ySteps = 4
        for step in 0...ySteps {
            let fraction = CGFloat(step) / CGFloat(ySteps)
            let y = plot.maxY - plot.height * fraction
            var hLine = Path()
            hLine.move(to: CGPoint(x: plot.minX, y: y))
            hLine.addLine(to: CGPoint(x: plot.maxX, y: y))
            let isBaseline = step == 0
            context.stroke(
                hLine,
                with: .color(isBaseline ? axisColor.opacity(0.65) : gridColor),
                style: StrokeStyle(lineWidth: isBaseline ? 0.9 : 0.55, dash: isBaseline ? [] : [2, 4])
            )
            let pVal = maxPressureAxis * Double(fraction)
            drawCanvasLabel(
                context: &context,
                text: Self.formatTick(pVal),
                color: isBaseline ? mutedColor : pressureColor.opacity(0.88),
                at: CGPoint(x: plot.minX - 5, y: y),
                anchor: .trailing
            )
        }

        let xSteps = 4
        for step in 0...xSteps {
            let fraction = CGFloat(step) / CGFloat(xSteps)
            let x = plot.minX + plot.width * fraction
            var vLine = Path()
            vLine.move(to: CGPoint(x: x, y: plot.minY))
            vLine.addLine(to: CGPoint(x: x, y: plot.maxY))
            let isLeftAxis = step == 0
            context.stroke(
                vLine,
                with: .color(isLeftAxis ? axisColor.opacity(0.65) : gridColor),
                style: StrokeStyle(lineWidth: isLeftAxis ? 0.9 : 0.55, dash: isLeftAxis ? [] : [2, 4])
            )
            let qVal = maxFlowAxis * Double(fraction)
            let anchor: UnitPoint = step == 0 ? .leading : (step == xSteps ? .trailing : .center)
            let text = step == xSteps ? "\(Self.formatTick(qVal)) mL/s" : Self.formatTick(qVal)
            drawCanvasLabel(
                context: &context,
                text: text,
                color: step == xSteps ? flowColor.opacity(0.92) : mutedColor,
                at: CGPoint(x: x, y: plot.maxY + 11),
                anchor: anchor
            )
        }

        // Top-left pressure axis unit
        drawCanvasLabel(
            context: &context,
            text: "bar",
            color: pressureColor,
            at: CGPoint(x: plot.minX - 5, y: plot.minY - 10),
            anchor: .trailing
        )
    }

    private func drawIsoResistanceRays(
        context: inout GraphicsContext,
        plot: CGRect,
        rayColor: Color,
        labelColor: Color
    ) {
        let origin = CGPoint(x: plot.minX, y: plot.maxY)
        var placedTopXs: [CGFloat] = []

        for ray in isoRays {
            let endPt = CGPoint(
                x: xForFlow(ray.endFlowMlPerSec, in: plot),
                y: yForPressure(ray.endPressureBar, in: plot)
            )
            var path = Path()
            path.move(to: origin)
            path.addLine(to: endPt)
            context.stroke(
                path,
                with: .color(rayColor),
                style: StrokeStyle(lineWidth: 0.9, dash: [4, 4])
            )

            let rText = "R=\(Self.formatTick(ray.resistanceBarPerMlS))"
            let hitsRightEdge = abs(ray.endFlowMlPerSec - maxFlowAxis) < 1e-4
                && ray.endPressureBar < maxPressureAxis - 0.15

            if hitsRightEdge {
                let labelPos = CGPoint(x: max(plot.minX + 18, endPt.x - 4), y: max(plot.minY + 10, endPt.y - 3))
                drawCanvasLabel(
                    context: &context,
                    text: rText,
                    color: labelColor,
                    at: labelPos,
                    anchor: .bottomTrailing,
                    fontSize: 9.5
                )
            } else {
                let tooCloseToExisting = placedTopXs.contains { abs($0 - endPt.x) < 30 }
                if tooCloseToExisting {
                    // Step slightly back along the ray to prevent top-edge label collisions on narrow phones.
                    let t: CGFloat = 0.78
                    let midPt = CGPoint(
                        x: origin.x + (endPt.x - origin.x) * t,
                        y: origin.y + (endPt.y - origin.y) * t
                    )
                    drawCanvasLabel(
                        context: &context,
                        text: rText,
                        color: labelColor,
                        at: CGPoint(x: min(plot.maxX - 18, midPt.x + 3), y: midPt.y),
                        anchor: .leading,
                        fontSize: 9.5
                    )
                } else {
                    placedTopXs.append(endPt.x)
                    let clampedX = min(max(endPt.x, plot.minX + 18), plot.maxX - 18)
                    drawCanvasLabel(
                        context: &context,
                        text: rText,
                        color: labelColor,
                        at: CGPoint(x: clampedX, y: plot.minY + 3),
                        anchor: .top,
                        fontSize: 9.5
                    )
                }
            }
        }
    }

    private func drawStageColoredTrajectory(
        points: [PhasePortraitPoint],
        stageColors: [Color],
        fallbackColor: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        guard points.count >= 2 else { return }

        struct StyleKey: Equatable {
            let band: Int
            let effective: Bool
            let brewing: Bool
        }

        var currentKey: StyleKey? = nil
        var activePath = Path()

        func flush() {
            guard let key = currentKey, !activePath.isEmpty else { return }
            let baseColor = resolvedStageColor(band: key.band, stageColors: stageColors, fallback: fallbackColor)
            let style: StrokeStyle
            let strokeColor: Color
            if !key.brewing {
                strokeColor = baseColor.opacity(0.28)
                style = StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round, dash: [3, 3])
            } else if key.effective {
                strokeColor = baseColor.opacity(0.96)
                style = StrokeStyle(lineWidth: 2.75, lineCap: .round, lineJoin: .round)
            } else {
                strokeColor = baseColor.opacity(0.50)
                style = StrokeStyle(lineWidth: 1.65, lineCap: .round, lineJoin: .round)
            }
            context.stroke(activePath, with: .color(strokeColor), style: style)
        }

        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            let key = StyleKey(
                band: curr.stageBand,
                effective: curr.inEffectiveZone || prev.inEffectiveZone,
                brewing: curr.brewing && prev.brewing
            )
            let p0 = plotPoint(for: prev, in: plot)
            let p1 = plotPoint(for: curr, in: plot)
            if key != currentKey {
                flush()
                currentKey = key
                activePath = Path()
                activePath.move(to: p0)
                activePath.addLine(to: p1)
            } else {
                activePath.addLine(to: p1)
            }
        }
        flush()
    }

    private func drawMonochromeTrajectory(
        points: [PhasePortraitPoint],
        color: Color,
        dashed: Bool,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        guard points.count >= 2 else { return }

        struct StyleKey: Equatable {
            let effective: Bool
            let brewing: Bool
        }

        var currentKey: StyleKey? = nil
        var activePath = Path()

        func flush() {
            guard let key = currentKey, !activePath.isEmpty else { return }
            let opacity: Double
            let width: CGFloat
            let dashPattern: [CGFloat]
            if !key.brewing {
                opacity = 0.25
                width = 1.15
                dashPattern = dashed ? [3, 4] : [3, 3]
            } else if key.effective {
                opacity = dashed ? 0.90 : 0.96
                width = dashed ? 2.2 : 2.7
                dashPattern = dashed ? [6, 4] : []
            } else {
                opacity = 0.48
                width = dashed ? 1.45 : 1.65
                dashPattern = dashed ? [5, 4] : []
            }
            context.stroke(
                activePath,
                with: .color(color.opacity(opacity)),
                style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: dashPattern)
            )
        }

        for idx in 1..<points.count {
            let prev = points[idx - 1]
            let curr = points[idx]
            let key = StyleKey(
                effective: curr.inEffectiveZone || prev.inEffectiveZone,
                brewing: curr.brewing && prev.brewing
            )
            let p0 = plotPoint(for: prev, in: plot)
            let p1 = plotPoint(for: curr, in: plot)
            if key != currentKey {
                flush()
                currentKey = key
                activePath = Path()
                activePath.move(to: p0)
                activePath.addLine(to: p1)
            } else {
                activePath.addLine(to: p1)
            }
        }
        flush()
    }

    private func drawDirectionChevrons(
        points: [PhasePortraitPoint],
        stageColors: [Color],
        fallbackColor: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        let effectiveIndices = points.indices.filter { points[$0].inEffectiveZone && points[$0].brewing }
        let candidateIndices = effectiveIndices.count >= 6
            ? [effectiveIndices[effectiveIndices.count / 3], effectiveIndices[(effectiveIndices.count * 2) / 3]]
            : (points.count >= 6 ? [points.count / 2] : [])

        for idx in candidateIndices where idx > 0 && idx < points.count {
            let p0 = plotPoint(for: points[idx - 1], in: plot)
            let p1 = plotPoint(for: points[idx], in: plot)
            let dx = p1.x - p0.x
            let dy = p1.y - p0.y
            let len = hypot(dx, dy)
            guard len >= 5.0 else { continue }
            let ux = dx / len
            let uy = dy / len
            let wing: CGFloat = 5.2
            let back: CGFloat = 4.2
            let tip = p1
            let left = CGPoint(x: tip.x - ux * back - uy * wing * 0.55, y: tip.y - uy * back + ux * wing * 0.55)
            let right = CGPoint(x: tip.x - ux * back + uy * wing * 0.55, y: tip.y - uy * back - ux * wing * 0.55)
            var chevron = Path()
            chevron.move(to: left)
            chevron.addLine(to: tip)
            chevron.addLine(to: right)
            let color = resolvedStageColor(band: points[idx].stageBand, stageColors: stageColors, fallback: fallbackColor)
            context.stroke(
                chevron,
                with: .color(color.opacity(0.92)),
                style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func drawStartMarker(
        point: PhasePortraitPoint,
        color: Color,
        canvasBg: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        let center = plotPoint(for: point, in: plot)
        let haloR: CGFloat = 5.8
        let ringR: CGFloat = 4.2
        let coreR: CGFloat = 1.6
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - haloR, y: center.y - haloR, width: haloR * 2, height: haloR * 2)),
            with: .color(canvasBg)
        )
        context.stroke(
            Path(ellipseIn: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2)),
            with: .color(color),
            style: StrokeStyle(lineWidth: 1.8)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - coreR, y: center.y - coreR, width: coreR * 2, height: coreR * 2)),
            with: .color(color)
        )
    }

    private func drawSpikeDiamonds(
        points: [PhasePortraitPoint],
        color: Color,
        filled: Bool,
        canvasBg: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        for pt in points where pt.isChannelSpike {
            let c = plotPoint(for: pt, in: plot)
            let halo = diamondPath(center: c, radius: 6.4)
            let diamond = diamondPath(center: c, radius: 4.8)
            context.fill(halo, with: .color(canvasBg))
            if filled {
                context.fill(diamond, with: .color(color))
            } else {
                context.stroke(diamond, with: .color(color), style: StrokeStyle(lineWidth: 1.75))
            }
        }
    }

    private func diamondPath(center: CGPoint, radius: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: center.x, y: center.y - radius))
        path.addLine(to: CGPoint(x: center.x + radius, y: center.y))
        path.addLine(to: CGPoint(x: center.x, y: center.y + radius))
        path.addLine(to: CGPoint(x: center.x - radius, y: center.y))
        path.closeSubpath()
        return path
    }

    private func drawSingleActiveCursor(
        point: PhasePortraitPoint,
        color: Color,
        guideColor: Color,
        canvasBg: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        let c = plotPoint(for: point, in: plot)

        var guides = Path()
        guides.move(to: CGPoint(x: plot.minX, y: c.y))
        guides.addLine(to: c)
        guides.move(to: CGPoint(x: c.x, y: plot.maxY))
        guides.addLine(to: c)
        context.stroke(guides, with: .color(guideColor), style: StrokeStyle(lineWidth: 1.0, dash: [3, 3]))

        let outerR: CGFloat = 7.4
        let ringR: CGFloat = 5.4
        let innerR: CGFloat = 2.2
        context.fill(
            Path(ellipseIn: CGRect(x: c.x - outerR, y: c.y - outerR, width: outerR * 2, height: outerR * 2)),
            with: .color(canvasBg)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: c.x - ringR, y: c.y - ringR, width: ringR * 2, height: ringR * 2)),
            with: .color(color)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: c.x - innerR, y: c.y - innerR, width: innerR * 2, height: innerR * 2)),
            with: .color(canvasBg)
        )
    }

    private func drawDualActiveCursor(
        primary: PhasePortraitPoint?,
        reference: PhasePortraitPoint?,
        primaryColor: Color,
        referenceColor: Color,
        connectorColor: Color,
        canvasBg: Color,
        plot: CGRect,
        context: inout GraphicsContext
    ) {
        let posA = primary.map { plotPoint(for: $0, in: plot) }
        let posB = reference.map { plotPoint(for: $0, in: plot) }

        if let a = posA, let b = posB {
            var connector = Path()
            connector.move(to: a)
            connector.addLine(to: b)
            context.stroke(
                connector,
                with: .color(connectorColor.opacity(0.68)),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [4, 3])
            )
        }

        if let b = posB {
            drawCursorDot(center: b, color: referenceColor, canvasBg: canvasBg, context: &context)
        }
        if let a = posA {
            drawCursorDot(center: a, color: primaryColor, canvasBg: canvasBg, context: &context)
        }
    }

    private func drawCursorDot(
        center: CGPoint,
        color: Color,
        canvasBg: Color,
        context: inout GraphicsContext
    ) {
        let outerR: CGFloat = 7.0
        let ringR: CGFloat = 5.0
        let innerR: CGFloat = 2.0
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - outerR, y: center.y - outerR, width: outerR * 2, height: outerR * 2)),
            with: .color(canvasBg)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2)),
            with: .color(color)
        )
        context.fill(
            Path(ellipseIn: CGRect(x: center.x - innerR, y: center.y - innerR, width: innerR * 2, height: innerR * 2)),
            with: .color(canvasBg)
        )
    }

    private func drawCanvasLabel(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        at point: CGPoint,
        anchor: UnitPoint,
        fontSize: CGFloat = 10
    ) {
        let resolved = context.resolve(
            Text(verbatim: text)
                .font(.system(size: fontSize, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundColor(color)
        )
        context.draw(resolved, at: point, anchor: anchor)
    }

    private static func formatTick(_ value: Double) -> String {
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.05 {
            return String(format: "%.0f", locale: posix, roundedInt)
        }
        return String(format: "%.1f", locale: posix, value)
    }
}

// MARK: - Compact Chronological Scrub Timeline Bar (UIKit HorizontalChartScrubOverlay)

private struct PhasePortraitScrubTimelineBar: View {
    private static let posix = Locale(identifier: "en_US_POSIX")

    let timeStartMs: Int64
    let timeEndMs: Int64
    let activeElapsedMs: Int64?
    let activeNormalizedX: Double?
    let isDualMode: Bool
    let stageBand: Int
    let photoWallpaper: Bool
    let onScrubNormalizedX: (Double) -> Void
    let onScrubEnd: () -> Void
    let onClear: () -> Void

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var accentColor: Color {
        if isDualMode {
            return theme.pressure
        }
        guard !theme.stageColors.isEmpty else { return theme.primary }
        return theme.stageColors[abs(stageBand) % theme.stageColors.count]
    }

    var body: some View {
        let totalSec = Double(max(timeEndMs, 0)) / 1_000.0
        let startSec = Double(max(timeStartMs, 0)) / 1_000.0

        HStack(spacing: 8) {
            Text(verbatim: String(format: "%.0fs", locale: Self.posix, startSec))
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
                .monospacedDigit()

            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let trackHeight: CGFloat = 5
                    let midY = size.height * 0.5
                    let inset: CGFloat = 7
                    let usableWidth = max(size.width - inset * 2, 1)
                    let trackRect = CGRect(
                        x: inset,
                        y: midY - trackHeight * 0.5,
                        width: usableWidth,
                        height: trackHeight
                    )
                    context.fill(
                        Path(roundedRect: trackRect, cornerRadius: trackHeight * 0.5),
                        with: .color(theme.border.opacity(theme.isDark ? 0.55 : 0.45))
                    )

                    if let progress = activeNormalizedX {
                        let clamped = CGFloat(min(max(progress, 0.0), 1.0))
                        let fillRect = CGRect(
                            x: inset,
                            y: midY - trackHeight * 0.5,
                            width: max(trackHeight, usableWidth * clamped),
                            height: trackHeight
                        )
                        context.fill(
                            Path(roundedRect: fillRect, cornerRadius: trackHeight * 0.5),
                            with: .color(accentColor)
                        )
                        let thumbX = inset + usableWidth * clamped
                        let thumbR: CGFloat = 6.5
                        context.fill(
                            Path(ellipseIn: CGRect(x: thumbX - thumbR, y: midY - thumbR, width: thumbR * 2, height: thumbR * 2)),
                            with: .color(accentColor)
                        )
                        let innerR: CGFloat = 2.6
                        context.fill(
                            Path(ellipseIn: CGRect(x: thumbX - innerR, y: midY - innerR, width: innerR * 2, height: innerR * 2)),
                            with: .color(theme.surface)
                        )
                    }
                }
                .allowsHitTesting(false)

                GeometryReader { geo in
                    let inset: CGFloat = 7
                    let usableWidth = max(geo.size.width - inset * 2, 1)
                    HorizontalChartScrubOverlay(
                        onDragX: { locationX in
                            let normalized = Double((locationX - inset) / usableWidth)
                            onScrubNormalizedX(min(max(normalized, 0.0), 1.0))
                        },
                        onEnd: onScrubEnd
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .accessibilityIdentifier("history_pq_scrub_timeline")

            Text(verbatim: String(format: "%.1fs", locale: Self.posix, totalSec))
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
                .monospacedDigit()

            if activeElapsedMs != nil {
                Button(action: onClear) {
                    Text(strings.bi("清除", "Clear"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .padding(.horizontal, 10)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiSubtle(shape: .capsule))
                .accessibilityIdentifier("history_pq_scrub_clear")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 48)
        .hoyiSurface(
            activeElapsedMs != nil ? .selectedCard : .innerCell,
            cornerRadius: theme.innerCellRadius,
            photoWallpaper: photoWallpaper
        )
    }
}

// MARK: - 100% Raw Unsmoothed Scrub Readout Panel

private struct PhasePortraitReadoutPanel: View {
    private static let posix = Locale(identifier: "en_US_POSIX")

    let isDualMode: Bool
    let primaryLabel: String
    let referenceLabel: String
    let primaryPoint: PhasePortraitPoint?
    let referencePoint: PhasePortraitPoint?
    let waterFlowColor: Color
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        Group {
            if isDualMode {
                if primaryPoint != nil || referencePoint != nil {
                    VStack(alignment: .leading, spacing: 6) {
                        if let ptA = primaryPoint {
                            dualReadoutRow(badge: primaryLabel, badgeColor: theme.pressure, point: ptA)
                        }
                        if let ptB = referencePoint {
                            dualReadoutRow(badge: referenceLabel, badgeColor: theme.weight, point: ptB)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history_pq_readout_bar")
                } else {
                    idleHintRow(
                        strings.bi(
                            "左右滑动相平面或时间轴，同步对比 A / B 同一时刻原始压力、流速与阻力",
                            "Drag horizontally across the plot or timeline to compare raw A / B values at matching times"
                        )
                    )
                }
            } else if let pt = primaryPoint {
                singleReadoutContent(point: pt)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("history_pq_readout_bar")
            } else {
                idleHintRow(
                    strings.bi(
                        "左右滑动相平面或时间轴，查看各时刻原始压力、流速、阻力与液重",
                        "Drag horizontally across the plot or timeline to inspect raw pressure, flow, resistance, and yield"
                    )
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }

    private func idleHintRow(_ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "hand.draw")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.muted)
            Text(text)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func singleReadoutContent(point: PhasePortraitPoint) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(verbatim: formatTime(point))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()

                Text(verbatim: formatPressure(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.pressure)
                    .monospacedDigit()

                Text(verbatim: formatFlow(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(waterFlowColor)
                    .monospacedDigit()

                Spacer(minLength: 0)

                if point.isChannelSpike {
                    Text(strings.bi("通道尖峰", "Spike"))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.alarm)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.alarm.opacity(theme.isDark ? 0.22 : 0.12))
                        )
                }
            }

            HStack(spacing: 10) {
                Text(verbatim: formatResistance(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()

                Text(verbatim: formatWeight(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.weight)
                    .monospacedDigit()

                if let leverText = formatLever(point) {
                    Text(verbatim: leverText)
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func dualReadoutRow(badge: String, badgeColor: Color, point: PhasePortraitPoint) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: badge)
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(badgeColor)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(verbatim: formatTime(point))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)

                Text(verbatim: formatPressure(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.pressure)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)

                Text(verbatim: formatFlow(point))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(waterFlowColor)
                    .monospacedDigit()
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)

                if point.isChannelSpike {
                    Text(strings.bi("尖峰", "Spike"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                        .foregroundStyle(theme.alarm)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule(style: .continuous)
                                .fill(theme.alarm.opacity(theme.isDark ? 0.22 : 0.12))
                        )
                }
            }

            HStack(spacing: 10) {
                Text(verbatim: formatResistance(point))
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()

                Text(verbatim: formatWeight(point))
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(theme.weight)
                    .monospacedDigit()

                if let leverText = formatLever(point) {
                    Text(verbatim: leverText)
                        .hoyiTypography(.caption, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }

                Spacer(minLength: 0)
            }
        }
    }

    private func formatTime(_ pt: PhasePortraitPoint) -> String {
        String(format: "t %.1fs", locale: Self.posix, pt.elapsedSeconds)
    }

    private func formatPressure(_ pt: PhasePortraitPoint) -> String {
        String(format: "P %.1f bar", locale: Self.posix, pt.rawPressureBar)
    }

    private func formatFlow(_ pt: PhasePortraitPoint) -> String {
        String(format: "Q %.1f mL/s", locale: Self.posix, pt.rawWaterFlowMlPerSec)
    }

    private func formatResistance(_ pt: PhasePortraitPoint) -> String {
        guard let r = pt.resistanceBarPerMlS else { return "R —" }
        return String(format: "R %.2f", locale: Self.posix, r)
    }

    private func formatWeight(_ pt: PhasePortraitPoint) -> String {
        if let bev = pt.beverageGrams {
            let prefix = strings.bi("液重", "Net")
            return "\(prefix) \(String(format: "%.1fg", locale: Self.posix, bev))"
        }
        if let scale = pt.weightGrams {
            let prefix = strings.bi("秤重", "Wt")
            return "\(prefix) \(String(format: "%.1fg", locale: Self.posix, scale))"
        }
        return strings.bi("液重 —", "Net —")
    }

    private func formatLever(_ pt: PhasePortraitPoint) -> String? {
        guard let pct = pt.leverOpeningPercent else { return nil }
        return strings.bi("拨杆 \(pct)%", "Lever \(pct)%")
    }
}

// MARK: - Empty State

private struct PhasePortraitEmptyStateView: View {
    let photoWallpaper: Bool

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(theme.muted)
            Text(strings.bi(
                "当前萃取采样不足，暂无法绘制 P–Q 相平面轨迹。",
                "Not enough telemetry samples to plot a P–Q phase portrait."
            ))
            .hoyiTypography(.caption)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
    }
}
