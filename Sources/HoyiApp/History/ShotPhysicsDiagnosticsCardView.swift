import HoyiData
import HoyiPresentation
import SwiftUI

/// Collapsible single-shot puck physics diagnostics card for `HistoryListAndDetailView`.
///
/// - Uses non-lazy `VStack` / `HStack` metric rows (safe under 440pt landscape Dynamic Island and 1 MB main-thread stack).
/// - Renders puck resistance `R(t)` and conductance derivative `dC/dt` with transient channeling spike highlights,
///   reusing UIKit `HorizontalChartScrubOverlay` so vertical `ScrollView` gestures yield immediately on iOS 26.
/// - Displays `"—"` honestly for scale-dependent metrics when no scale net-beverage sidecar exists.
struct ShotPhysicsDiagnosticsCardView: View {
    let model: ShotPhysicsSummaryCardModel
    let photoWallpaper: Bool
    @Binding var overlayOnMainChart: Bool
    var compactLandscape: Bool = false

    @State private var isExpanded: Bool = false
    @State private var scrubbedReadout: ShotPhysicsOverlayProjection.ScrubReadout? = nil
    @State private var hapticTrigger: Int = 0

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private var resistanceColor: Color {
        theme.isDark ? Color(red: 0.69, green: 0.56, blue: 0.98) : Color(red: 0.44, green: 0.27, blue: 0.80)
    }

    private var derivativeColor: Color {
        theme.isDark ? Color(red: 0.98, green: 0.66, blue: 0.34) : Color(red: 0.82, green: 0.42, blue: 0.08)
    }

    private var spikeColor: Color {
        theme.alarm
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerButton

            if isExpanded {
                VStack(alignment: .leading, spacing: 12) {
                    if model.overlay.hasDiagnosticCurves {
                        overlayToggleRow
                        ShotPhysicsOverlayCanvasChart(
                            overlay: model.overlay,
                            resistanceColor: resistanceColor,
                            derivativeColor: derivativeColor,
                            spikeColor: spikeColor,
                            photoWallpaper: photoWallpaper,
                            scrubbedReadout: $scrubbedReadout
                        )
                        .hoyiTypeBoundary()
                    }

                    metricsGrid

                    if !model.stageRows.isEmpty {
                        estimatedStagesSection
                    }

                    Text(model.methodologyFootnote)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
                .hoyiTypeBoundary()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .hoyiHaptic(.selection, trigger: hapticTrigger)
        .onChange(of: model.overlay.series.count) { _, _ in
            scrubbedReadout = nil
        }
        .hoyiTypeBoundary()
    }

    private var headerButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                isExpanded.toggle()
            }
            hapticTrigger &+= 1
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "waveform.path.ecg.rectangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.primary)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: model.headlineTitle)
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Text(verbatim: model.channelBadgeText)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle(toneColor(model.channelBadgeTone))
                        .lineLimit(2)
                }

                Spacer(minLength: 6)

                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("history_physics_diagnostics_toggle")
    }

    private var overlayToggleRow: some View {
        HStack(spacing: 8) {
            Button {
                overlayOnMainChart.toggle()
                hapticTrigger &+= 1
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: overlayOnMainChart ? "eye.fill" : "eye")
                        .font(.system(size: 12, weight: .semibold))
                    Text(strings.bi(
                        overlayOnMainChart ? "主图已叠加 R / 尖峰" : "主图叠加阻力 / 尖峰",
                        overlayOnMainChart ? "Main Chart R / Spikes ON" : "Overlay R / Spikes on Main Chart"
                    ))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                }
                .padding(.horizontal, 12)
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
            }
            .buttonStyle(overlayOnMainChart ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
            .accessibilityIdentifier("history_physics_main_overlay_toggle")

            Spacer(minLength: 0)
        }
    }

    private var metricsGrid: some View {
        let columnsCount = compactLandscape ? 3 : 2
        let rows: [[ShotPhysicsMetricTileModel]] = stride(from: 0, to: model.tiles.count, by: columnsCount).map { idx in
            Array(model.tiles[idx..<min(idx + columnsCount, model.tiles.count)])
        }

        return VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 8) {
                    ForEach(row) { tile in
                        metricTile(tile)
                    }
                    if row.count < columnsCount {
                        ForEach(0..<(columnsCount - row.count), id: \.self) { _ in
                            Color.clear.frame(maxWidth: .infinity, minHeight: 1)
                        }
                    }
                }
            }
        }
    }

    private func metricTile(_ tile: ShotPhysicsMetricTileModel) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: tile.title)
                .hoyiTypography(.caption, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            Text(verbatim: tile.valueText)
                .hoyiNumericReadout(.action, weightOverride: 700)
                .foregroundStyle(tile.tone == .muted ? theme.muted : toneColor(tile.tone, defaultInk: theme.ink))
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            if let footnote = tile.footnote, !footnote.isEmpty {
                Text(verbatim: footnote)
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("physics_tile_\(tile.id)")
    }

    private var estimatedStagesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(strings.bi("估算各段实测表现", "Estimated Stage Breakdown"))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)

            Text(verbatim: model.stageTableNotice)
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                ForEach(model.stageRows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(verbatim: "S\(row.stageIndex)")
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .foregroundStyle(theme.primary)
                                .monospacedDigit()
                            Text(verbatim: "\(row.modeLabel) \(row.targetText)")
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                                .foregroundStyle(theme.ink)
                                .monospacedDigit()
                            Spacer(minLength: 4)
                            Text(verbatim: "≤ \(row.thresholdText) · \(row.windowText)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }

                        HStack(spacing: 12) {
                            Text(verbatim: "P \(row.meanPressureText)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.pressure)
                                .monospacedDigit()
                            Text(verbatim: "Q \(row.meanFlowText)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.flow)
                                .monospacedDigit()
                            Text(verbatim: "T \(row.meanTempText)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.temperature)
                                .monospacedDigit()
                            Spacer(minLength: 0)
                            Text(verbatim: "n=\(row.sampleCount)")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: photoWallpaper)
                }
            }
        }
    }

    private func toneColor(_ tone: ShotPhysicsBadgeTone, defaultInk: Color? = nil) -> Color {
        switch tone {
        case .positive: return theme.success
        case .warning: return theme.preheatAmber
        case .muted: return theme.muted
        case .neutral: return defaultInk ?? theme.ink
        }
    }
}

// MARK: - Dedicated R(t) & dC/dt Diagnostic Canvas with UIKit HorizontalChartScrubOverlay

private struct ShotPhysicsOverlayCanvasChart: View {
    let overlay: ShotPhysicsOverlayProjection
    let resistanceColor: Color
    let derivativeColor: Color
    let spikeColor: Color
    let photoWallpaper: Bool
    @Binding var scrubbedReadout: ShotPhysicsOverlayProjection.ScrubReadout?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private let plotLeft: CGFloat = 38
    private let plotRight: CGFloat = 44
    private let plotTop: CGFloat = 18
    private let plotBottom: CGFloat = 20

    var body: some View {
        let tokens = ChartThemeTokens.resolve(theme.appearance)
        VStack(alignment: .leading, spacing: 6) {
            // Legend header
            HStack(spacing: 12) {
                HStack(spacing: 5) {
                    Circle().fill(resistanceColor).frame(width: 7, height: 7)
                    Text(strings.bi("粉饼阻力 R", "Resistance R"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 1.5).fill(derivativeColor).frame(width: 10, height: 2.5)
                    Text(verbatim: "dC/dt")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
                if !overlay.spikeMarkers.isEmpty {
                    HStack(spacing: 4) {
                        Circle().fill(spikeColor).frame(width: 6, height: 6)
                        Text(strings.bi("通道尖峰", "Spike"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(spikeColor)
                    }
                }
                Spacer(minLength: 0)
            }

            ZStack(alignment: .topLeading) {
                Canvas(rendersAsynchronously: true) { context, size in
                    let plot = CGRect(
                        x: plotLeft,
                        y: plotTop,
                        width: max(size.width - plotLeft - plotRight, 1),
                        height: max(size.height - plotTop - plotBottom, 1)
                    )

                    // Grid & zero line for dC/dt
                    let gridColor = tokens.embeddedGridMajor.color
                    for step in 0...4 {
                        let y = plot.minY + plot.height * CGFloat(step) / 4.0
                        var line = Path()
                        line.move(to: CGPoint(x: plot.minX, y: y))
                        line.addLine(to: CGPoint(x: plot.maxX, y: y))
                        let isMid = step == 2
                        context.stroke(
                            line,
                            with: .color(isMid ? tokens.embeddedAxisStroke.color.opacity(0.6) : gridColor),
                            style: StrokeStyle(lineWidth: isMid ? 0.85 : 0.6, dash: isMid ? [4, 3] : [2, 4])
                        )
                    }

                    // Left Y-axis: Resistance R
                    drawAxisText(
                        context: &context,
                        text: String(format: "%.0f", overlay.resistanceRange.high),
                        color: resistanceColor,
                        point: CGPoint(x: plot.minX - 4, y: plot.minY + 3),
                        anchor: .trailing
                    )
                    drawAxisText(
                        context: &context,
                        text: "0",
                        color: resistanceColor,
                        point: CGPoint(x: plot.minX - 4, y: plot.maxY - 2),
                        anchor: .trailing
                    )
                    drawAxisText(
                        context: &context,
                        text: "R",
                        color: resistanceColor,
                        point: CGPoint(x: plot.minX - 4, y: plot.minY - 9),
                        anchor: .trailing
                    )

                    // Right Y-axis: dC/dt
                    drawAxisText(
                        context: &context,
                        text: String(format: "+%.1f", overlay.derivativeRange.high),
                        color: derivativeColor,
                        point: CGPoint(x: plot.maxX + 4, y: plot.minY + 3),
                        anchor: .leading
                    )
                    drawAxisText(
                        context: &context,
                        text: "0",
                        color: theme.muted,
                        point: CGPoint(x: plot.maxX + 4, y: plot.midY),
                        anchor: .leading
                    )
                    drawAxisText(
                        context: &context,
                        text: String(format: "%.1f", overlay.derivativeRange.low),
                        color: derivativeColor,
                        point: CGPoint(x: plot.maxX + 4, y: plot.maxY - 2),
                        anchor: .leading
                    )

                    // X-axis ticks
                    let totalSec = Int(max(overlay.timeEndMs, 1_000) / 1_000)
                    drawAxisText(context: &context, text: "0s", color: theme.muted, point: CGPoint(x: plot.minX, y: plot.maxY + 10), anchor: .leading)
                    drawAxisText(context: &context, text: "\(totalSec / 2)s", color: theme.muted, point: CGPoint(x: plot.midX, y: plot.maxY + 10), anchor: .center)
                    drawAxisText(context: &context, text: "\(totalSec)s", color: theme.muted, point: CGPoint(x: plot.maxX, y: plot.maxY + 10), anchor: .trailing)

                    // dC/dt segments (dashed)
                    strokeSegments(
                        overlay.conductanceDerivativeSegments,
                        range: overlay.derivativeRange,
                        color: derivativeColor.opacity(0.9),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round, dash: [4, 3]),
                        in: &context,
                        plot: plot
                    )

                    // Resistance R segments (solid)
                    strokeSegments(
                        overlay.resistanceSegments,
                        range: overlay.resistanceRange,
                        color: resistanceColor,
                        style: StrokeStyle(lineWidth: 2.1, lineCap: .round, lineJoin: .round),
                        in: &context,
                        plot: plot
                    )

                    // Transient channeling spike markers
                    for spike in overlay.spikeMarkers {
                        let x = CGFloat(ChartScrubMath.xForTime(
                            spike.elapsedMs,
                            plotLeft: Double(plot.minX),
                            plotRight: Double(plot.maxX),
                            timeStartMs: overlay.timeStartMs,
                            timeEndMs: overlay.timeEndMs
                        ))
                        let clampedD = min(max(spike.conductanceDerivative, overlay.derivativeRange.low), overlay.derivativeRange.high)
                        let y = CGFloat(ChartScrubMath.yForValue(
                            clampedD,
                            range: overlay.derivativeRange,
                            plotTop: Double(plot.minY),
                            plotBottom: Double(plot.maxY)
                        ))
                        var vLine = Path()
                        vLine.move(to: CGPoint(x: x, y: plot.minY))
                        vLine.addLine(to: CGPoint(x: x, y: plot.maxY))
                        context.stroke(vLine, with: .color(spikeColor.opacity(0.32)), style: StrokeStyle(lineWidth: 1.0, dash: [3, 3]))
                        context.fill(
                            Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)),
                            with: .color(spikeColor)
                        )
                    }

                    // Active scrub crosshair
                    if let readout = scrubbedReadout {
                        let x = CGFloat(ChartScrubMath.xForTime(
                            readout.elapsedMs,
                            plotLeft: Double(plot.minX),
                            plotRight: Double(plot.maxX),
                            timeStartMs: overlay.timeStartMs,
                            timeEndMs: overlay.timeEndMs
                        ))
                        let clampedX = min(max(x, plot.minX), plot.maxX)
                        var crosshair = Path()
                        crosshair.move(to: CGPoint(x: clampedX, y: plot.minY))
                        crosshair.addLine(to: CGPoint(x: clampedX, y: plot.maxY))
                        context.stroke(crosshair, with: .color(theme.ink.opacity(0.55)), style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    }
                }

                // UIKit horizontal-only pan overlay yielding vertical drags to enclosing ScrollView on frame 1
                GeometryReader { geo in
                    let plotMinX = plotLeft
                    let plotMaxX = max(plotMinX + 1, geo.size.width - plotRight)
                    HorizontalChartScrubOverlay { locationX in
                        let rawMs = ChartScrubMath.timeForX(
                            Double(locationX),
                            plotLeft: Double(plotMinX),
                            plotRight: Double(plotMaxX),
                            timeStartMs: overlay.timeStartMs,
                            timeEndMs: overlay.timeEndMs
                        )
                        scrubbedReadout = overlay.scrubReadout(near: rawMs)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 156)
            .background(
                RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                    .fill(photoWallpaper ? tokens.embeddedChartSurface.color.opacity(0.92) : tokens.embeddedChartSurface.color)
            )
            .clipShape(RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous))

            // Scrub readout bar
            HStack(spacing: 8) {
                if let readout = scrubbedReadout {
                    let tStr = String(format: "%.1fs", readout.elapsedSeconds)
                    let rStr = readout.puckResistanceBarPerMlS.map { String(format: "R %.2f", $0) } ?? "R —"
                    let dStr = readout.conductanceDerivative.map { String(format: "dC/dt %+.2f", $0) } ?? "dC/dt —"
                    Text(verbatim: "\(tStr) · \(rStr) · \(dStr)\(readout.isChannelSpike ? " · ⚡" : "")")
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(readout.isChannelSpike ? spikeColor : theme.ink)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)

                    Spacer(minLength: 4)

                    Button {
                        scrubbedReadout = nil
                    } label: {
                        Text(strings.bi("清除", "Clear"))
                            .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                            .foregroundStyle(theme.primary)
                            .padding(.horizontal, 10)
                            .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(strings.bi(
                        "左右滑动诊断图可查看各时刻阻力 R 与导流度变化率 dC/dt",
                        "Drag horizontally across the diagnostic plot to inspect R and dC/dt"
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func strokeSegments(
        _ segments: [[ChartValue]],
        range: ChartRange,
        color: Color,
        style: StrokeStyle,
        in context: inout GraphicsContext,
        plot: CGRect
    ) {
        for segment in segments where segment.count >= 2 {
            var path = Path()
            for (idx, item) in segment.enumerated() {
                let x = CGFloat(ChartScrubMath.xForTime(
                    item.elapsedMs,
                    plotLeft: Double(plot.minX),
                    plotRight: Double(plot.maxX),
                    timeStartMs: overlay.timeStartMs,
                    timeEndMs: overlay.timeEndMs
                ))
                let clamped = min(max(item.value, range.low), range.high)
                let y = CGFloat(ChartScrubMath.yForValue(
                    clamped,
                    range: range,
                    plotTop: Double(plot.minY),
                    plotBottom: Double(plot.maxY)
                ))
                let pt = CGPoint(x: x, y: y)
                if idx == 0 {
                    path.move(to: pt)
                } else {
                    path.addLine(to: pt)
                }
            }
            context.stroke(path, with: .color(color), style: style)
        }
    }

    private func drawAxisText(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        point: CGPoint,
        anchor: UnitPoint
    ) {
        let resolved = context.resolve(
            Text(verbatim: text)
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundColor(color)
        )
        context.draw(resolved, at: point, anchor: anchor)
    }
}
