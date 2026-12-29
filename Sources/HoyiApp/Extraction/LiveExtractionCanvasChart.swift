import HoyiData
import HoyiPresentation
import SwiftUI

enum ExtractionChartMetric: String, CaseIterable, Identifiable, Sendable {
    case pressure
    case flow
    case temperature
    case weight

    var id: String { rawValue }
}

/// 60fps SwiftUI `Canvas` 4-metric chart (pressure / flow / temperature / weight).
/// - Uses locked immutable semantic colors from `HoyiTheme`.
/// - Soft dashed horizontal gridlines, subtle segmented vertical pressure gradient fill,
///   and non-overlapping right-edge live value pills on wide `.allScales` charts.
/// - Switches between `.allScales` (`>=320pt` plot width) and `.focusedScale` (narrow Split View).
/// - Strictly zero interpolation across missing scale weight gaps.
struct LiveExtractionCanvasChart: View {
    let points: [ShotPoint]
    let axisMode: TaskChartAxisMode
    var height: CGFloat = 260
    var photoWallpaper: Bool = false

    @State private var focusedMetric: ExtractionChartMetric = .pressure

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let pointsSnapshot = points
        let mode = axisMode
        let activeMetric = focusedMetric
        let gridColor = theme.hairlineColor.opacity(theme.isDark ? 0.65 : 0.72)
        let isDark = theme.isDark
        let pressureColor = theme.pressure
        let flowColor = theme.flow
        let tempColor = theme.temperature
        let weightColor = theme.weight
        let mutedColor = theme.muted

        VStack(alignment: .leading, spacing: 8) {
            if mode == .focusedScale {
                focusedMetricSelector
            } else {
                legendRow
            }

            Canvas(rendersAsynchronously: true) { context, size in
                let leftGutter: CGFloat = mode == .allScales ? 42 : 40
                let rightGutter: CGFloat = mode == .allScales ? 58 : 14
                let topGutter: CGFloat = 14
                let bottomGutter: CGFloat = 22
                let plot = CGRect(
                    x: leftGutter,
                    y: topGutter,
                    width: max(size.width - leftGutter - rightGutter, 1),
                    height: max(size.height - topGutter - bottomGutter, 1)
                )

                // Soft dashed horizontal gridlines (4 divisions, zero hard box border)
                for step in 0...4 {
                    let y = plot.minY + plot.height * CGFloat(step) / 4.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    let strokeStyle = step == 4
                        ? StrokeStyle(lineWidth: 0.75)
                        : StrokeStyle(lineWidth: 0.75, dash: [3, 4])
                    context.stroke(grid, with: .color(gridColor), style: strokeStyle)
                }

                let maxTimeMs = max(Double(pointsSnapshot.last?.elapsedMs ?? 0), 30_000.0)
                let visibleMetrics: [ExtractionChartMetric] = mode == .allScales
                    ? ExtractionChartMetric.allCases
                    : [activeMetric]

                // Y-axis tick labels
                if mode == .allScales {
                    Self.drawAxisLabel(context: &context, text: "12 bar", color: pressureColor, point: CGPoint(x: leftGutter - 5, y: plot.minY + 4), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "0 bar", color: pressureColor, point: CGPoint(x: leftGutter - 5, y: plot.maxY - 2), anchor: .trailing)
                    if pointsSnapshot.isEmpty {
                        Self.drawAxisLabel(context: &context, text: "60 g", color: weightColor, point: CGPoint(x: plot.maxX + 6, y: plot.minY + 4), anchor: .leading)
                        Self.drawAxisLabel(context: &context, text: "0 g", color: weightColor, point: CGPoint(x: plot.maxX + 6, y: plot.maxY - 2), anchor: .leading)
                    }
                } else {
                    let range = Self.axisRange(for: activeMetric)
                    let metricColor = Self.metricColor(
                        for: activeMetric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    Self.drawAxisLabel(context: &context, text: range.topLabel, color: metricColor, point: CGPoint(x: leftGutter - 5, y: plot.minY + 4), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: range.bottomLabel, color: metricColor, point: CGPoint(x: leftGutter - 5, y: plot.maxY - 2), anchor: .trailing)
                }

                // Time axis labels
                let totalSec = Int(maxTimeMs / 1_000.0)
                Self.drawAxisLabel(context: &context, text: "0s", color: mutedColor, point: CGPoint(x: plot.minX, y: plot.maxY + 12), anchor: .leading)
                Self.drawAxisLabel(context: &context, text: "\(totalSec / 2)s", color: mutedColor, point: CGPoint(x: plot.midX, y: plot.maxY + 12), anchor: .center)
                Self.drawAxisLabel(context: &context, text: "\(totalSec)s", color: mutedColor, point: CGPoint(x: plot.maxX, y: plot.maxY + 12), anchor: .trailing)

                guard !pointsSnapshot.isEmpty else { return }

                // Subtle vertical pressure gradient fill beneath the pressure trace
                if visibleMetrics.contains(.pressure) {
                    Self.drawPressureAreaGradient(
                        points: pointsSnapshot,
                        color: pressureColor,
                        isDark: isDark,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs
                    )
                }

                var rightEdgeCandidates: [RightEdgePill] = []

                for metric in visibleMetrics {
                    let seriesColor = Self.metricColor(
                        for: metric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    let lastPoint = Self.drawSeries(
                        metric: metric,
                        points: pointsSnapshot,
                        color: seriesColor,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs,
                        lineWidth: mode == .focusedScale ? 2.6 : 2.1
                    )
                    if mode == .allScales, let lastPoint, let formatted = Self.compactPillValue(for: metric, in: lastPoint.sample) {
                        rightEdgeCandidates.append(
                            RightEdgePill(
                                targetY: lastPoint.position.y,
                                label: formatted,
                                color: seriesColor
                            )
                        )
                    }
                }

                // Non-overlapping color-coded right-edge live value pills on wide charts
                if mode == .allScales, !rightEdgeCandidates.isEmpty {
                    Self.drawRightEdgePills(
                        candidates: rightEdgeCandidates,
                        in: &context,
                        plot: plot,
                        rightGutter: rightGutter,
                        isDark: isDark
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: photoWallpaper)
        }
        .hoyiHaptic(.selection, trigger: focusedMetric)
    }

    private var legendRow: some View {
        HStack(spacing: 14) {
            ForEach(ExtractionChartMetric.allCases) { metric in
                HStack(spacing: 6) {
                    Circle()
                        .fill(color(for: metric))
                        .frame(width: 7, height: 7)
                    Text(label(for: metric))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var focusedMetricSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ExtractionChartMetric.allCases) { metric in
                    let selected = focusedMetric == metric
                    Button {
                        focusedMetric = metric
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(selected ? theme.onPrimary : color(for: metric))
                                .frame(width: 7, height: 7)
                            Text(label(for: metric))
                                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                }
            }
        }
    }

    // MARK: - Canvas Rendering Helpers

    private struct SeriesEndpoint {
        let position: CGPoint
        let sample: ShotPoint
    }

    private struct RightEdgePill {
        let targetY: CGFloat
        let label: String
        let color: Color
    }

    nonisolated private static func drawPressureAreaGradient(
        points: [ShotPoint],
        color: Color,
        isDark: Bool,
        in context: inout GraphicsContext,
        plot: CGRect,
        maxTimeMs: Double
    ) {
        var segmentPoints: [CGPoint] = []
        let gradient = Gradient(colors: [
            color.opacity(isDark ? 0.22 : 0.14),
            color.opacity(0.01)
        ])
        let shading = GraphicsContext.Shading.linearGradient(
            gradient,
            startPoint: CGPoint(x: plot.midX, y: plot.minY),
            endPoint: CGPoint(x: plot.midX, y: plot.maxY)
        )

        func flushSegment() {
            guard segmentPoints.count >= 2 else {
                segmentPoints.removeAll(keepingCapacity: true)
                return
            }
            let cubics = MonotoneCubicSpline.cubics(
                points: segmentPoints.map { MonotoneCubicPoint(x: Double($0.x), y: Double($0.y)) }
            )
            guard let firstCubic = cubics.first, let lastCubic = cubics.last else {
                segmentPoints.removeAll(keepingCapacity: true)
                return
            }
            var fillPath = Path()
            fillPath.move(to: CGPoint(x: firstCubic.start.x, y: Double(plot.maxY)))
            fillPath.addLine(to: CGPoint(x: firstCubic.start.x, y: firstCubic.start.y))
            for cubic in cubics {
                fillPath.addCurve(
                    to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                    control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                    control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                )
            }
            fillPath.addLine(to: CGPoint(x: lastCubic.end.x, y: Double(plot.maxY)))
            fillPath.closeSubpath()
            context.fill(fillPath, with: shading)
            segmentPoints.removeAll(keepingCapacity: true)
        }

        for sample in points {
            guard let normalizedY = normalizedValue(for: .pressure, in: sample) else {
                flushSegment()
                continue
            }
            let xRatio = min(max(Double(sample.elapsedMs) / maxTimeMs, 0), 1)
            let clampedY = min(max(normalizedY, 0), 1)
            segmentPoints.append(
                CGPoint(
                    x: plot.minX + CGFloat(xRatio) * plot.width,
                    y: plot.maxY - CGFloat(clampedY) * plot.height
                )
            )
        }
        flushSegment()
    }

    @discardableResult
    nonisolated private static func drawSeries(
        metric: ExtractionChartMetric,
        points: [ShotPoint],
        color: Color,
        in context: inout GraphicsContext,
        plot: CGRect,
        maxTimeMs: Double,
        lineWidth: CGFloat
    ) -> SeriesEndpoint? {
        var path = Path()
        var segmentPoints: [MonotoneCubicPoint] = []
        var endpoint: SeriesEndpoint? = nil

        func flushSegment() {
            defer { segmentPoints.removeAll(keepingCapacity: true) }
            guard segmentPoints.count >= 2 else { return }
            let cubics = MonotoneCubicSpline.cubics(points: segmentPoints)
            guard let first = cubics.first else { return }
            path.move(to: CGPoint(x: first.start.x, y: first.start.y))
            for cubic in cubics {
                path.addCurve(
                    to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                    control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                    control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                )
            }
        }

        for sample in points {
            guard let normalizedY = normalizedValue(for: metric, in: sample) else {
                // Break curve across missing scale samples (zero interpolation across gaps).
                flushSegment()
                continue
            }
            let xRatio = min(max(Double(sample.elapsedMs) / maxTimeMs, 0), 1)
            let clampedY = min(max(normalizedY, 0), 1)
            let px = Double(plot.minX) + xRatio * Double(plot.width)
            let py = Double(plot.maxY) - clampedY * Double(plot.height)
            segmentPoints.append(MonotoneCubicPoint(x: px, y: py))
            endpoint = SeriesEndpoint(position: CGPoint(x: px, y: py), sample: sample)
        }
        flushSegment()

        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )

        if let endpoint {
            let dotRect = CGRect(x: endpoint.position.x - 2.75, y: endpoint.position.y - 2.75, width: 5.5, height: 5.5)
            context.fill(Path(ellipseIn: dotRect), with: .color(color))
        }
        return endpoint
    }

    nonisolated private static func drawRightEdgePills(
        candidates: [RightEdgePill],
        in context: inout GraphicsContext,
        plot: CGRect,
        rightGutter: CGFloat,
        isDark: Bool
    ) {
        let sorted = candidates.sorted { $0.targetY < $1.targetY }
        let pillHeight: CGFloat = 15
        let minSpacing: CGFloat = 17
        let minY = plot.minY + pillHeight / 2
        let maxY = plot.maxY - pillHeight / 2

        var resolvedY: [CGFloat] = sorted.map { min(max($0.targetY, minY), maxY) }
        if resolvedY.count > 1 {
            // Forward pass: enforce minimum downward spacing
            for i in 1..<resolvedY.count {
                if resolvedY[i] - resolvedY[i - 1] < minSpacing {
                    resolvedY[i] = resolvedY[i - 1] + minSpacing
                }
            }
            // Backward pass: clamp bottom and push upward if needed
            if let last = resolvedY.last, last > maxY {
                resolvedY[resolvedY.count - 1] = maxY
                for i in stride(from: resolvedY.count - 2, through: 0, by: -1) {
                    if resolvedY[i + 1] - resolvedY[i] < minSpacing {
                        resolvedY[i] = max(minY, resolvedY[i + 1] - minSpacing)
                    }
                }
            }
        }

        let pillWidth = max(42, rightGutter - 10)
        let pillX = plot.maxX + 5

        for (index, item) in sorted.enumerated() {
            let centerY = min(max(resolvedY[index], minY), maxY)
            let pillRect = CGRect(
                x: pillX,
                y: centerY - pillHeight / 2,
                width: pillWidth,
                height: pillHeight
            )
            let pillPath = Path(roundedRect: pillRect, cornerRadius: 5)
            context.fill(pillPath, with: .color(item.color.opacity(isDark ? 0.28 : 0.16)))
            context.stroke(pillPath, with: .color(item.color.opacity(isDark ? 0.65 : 0.45)), lineWidth: 0.75)

            let label = Text(item.label)
                .font(.system(size: 9.5, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(item.color)
            context.draw(
                label,
                at: CGPoint(x: pillRect.midX, y: pillRect.midY),
                anchor: .center
            )
        }
    }

    nonisolated private static func compactPillValue(for metric: ExtractionChartMetric, in point: ShotPoint) -> String? {
        switch metric {
        case .pressure:
            return String(format: "%.1fb", Double(point.pressureTenthsBar) / 10.0)
        case .flow:
            return String(format: "%.1f", Double(point.machineFlowTenthsMlPerSecond) / 10.0)
        case .temperature:
            return String(format: "%.0f°", Double(point.temperatureHundredthsC) / 100.0)
        case .weight:
            guard let w = point.weightHundredthsGram else { return nil }
            return String(format: "%.1fg", Double(w) / 100.0)
        }
    }

    nonisolated private static func drawAxisLabel(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        point: CGPoint,
        anchor: UnitPoint
    ) {
        context.draw(
            Text(text)
                .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(color),
            at: point,
            anchor: anchor
        )
    }

    nonisolated private static func normalizedValue(for metric: ExtractionChartMetric, in point: ShotPoint) -> Double? {
        switch metric {
        case .pressure:
            // 0...12 bar (tenths)
            return Double(point.pressureTenthsBar) / 120.0
        case .flow:
            // 0...10 ml/s (tenths)
            return Double(point.machineFlowTenthsMlPerSecond) / 100.0
        case .temperature:
            // 70...105°C (hundredths)
            return (Double(point.temperatureHundredthsC) / 100.0 - 70.0) / 35.0
        case .weight:
            guard let w = point.weightHundredthsGram else { return nil }
            // 0...60 g (hundredths)
            return Double(w) / 6_000.0
        }
    }

    nonisolated private static func axisRange(for metric: ExtractionChartMetric) -> (topLabel: String, bottomLabel: String) {
        switch metric {
        case .pressure: return ("12 bar", "0")
        case .flow: return ("10 ml/s", "0")
        case .temperature: return ("105°C", "70°C")
        case .weight: return ("60 g", "0 g")
        }
    }

    nonisolated private static func metricColor(
        for metric: ExtractionChartMetric,
        pressure: Color,
        flow: Color,
        temperature: Color,
        weight: Color
    ) -> Color {
        switch metric {
        case .pressure: return pressure
        case .flow: return flow
        case .temperature: return temperature
        case .weight: return weight
        }
    }

    private func color(for metric: ExtractionChartMetric) -> Color {
        Self.metricColor(
            for: metric,
            pressure: theme.pressure,
            flow: theme.flow,
            temperature: theme.temperature,
            weight: theme.weight
        )
    }

    private func label(for metric: ExtractionChartMetric) -> String {
        switch metric {
        case .pressure: return strings("task_chart_pressure")
        case .flow: return strings("task_chart_flow")
        case .temperature: return strings("task_chart_temperature")
        case .weight: return strings("task_chart_weight")
        }
    }
}
