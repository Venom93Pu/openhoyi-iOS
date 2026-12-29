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
/// Uses locked immutable semantic colors from `HoyiTheme`.
/// Switches between `.allScales` (`>=320pt` plot width) and `.focusedScale` (narrow Split View).
/// Never interpolates missing weight gaps.
struct LiveExtractionCanvasChart: View {
    let points: [ShotPoint]
    let axisMode: TaskChartAxisMode
    var height: CGFloat = 260

    @State private var focusedMetric: ExtractionChartMetric = .pressure

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    var body: some View {
        let pointsSnapshot = points
        let mode = axisMode
        let activeMetric = focusedMetric
        let borderColor = theme.border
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
                let leftGutter: CGFloat = mode == .allScales ? 42 : 38
                let rightGutter: CGFloat = mode == .allScales ? 42 : 12
                let topGutter: CGFloat = 12
                let bottomGutter: CGFloat = 22
                let plot = CGRect(
                    x: leftGutter,
                    y: topGutter,
                    width: max(size.width - leftGutter - rightGutter, 1),
                    height: max(size.height - topGutter - bottomGutter, 1)
                )

                // Horizontal grid lines (4 divisions)
                for step in 0...4 {
                    let y = plot.minY + plot.height * CGFloat(step) / 4.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(grid, with: .color(borderColor), lineWidth: 0.75)
                }

                // Plot border
                context.stroke(Path(plot), with: .color(borderColor), lineWidth: 1)

                let maxTimeMs = max(Double(pointsSnapshot.last?.elapsedMs ?? 0), 30_000.0)
                let visibleMetrics: [ExtractionChartMetric] = mode == .allScales
                    ? ExtractionChartMetric.allCases
                    : [activeMetric]

                // Y-axis tick labels
                if mode == .allScales {
                    Self.drawAxisLabel(context: &context, text: "12 bar", color: pressureColor, point: CGPoint(x: leftGutter - 4, y: plot.minY + 6), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "0 bar", color: pressureColor, point: CGPoint(x: leftGutter - 4, y: plot.maxY - 4), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: "60 g", color: weightColor, point: CGPoint(x: plot.maxX + 4, y: plot.minY + 6), anchor: .leading)
                    Self.drawAxisLabel(context: &context, text: "0 g", color: weightColor, point: CGPoint(x: plot.maxX + 4, y: plot.maxY - 4), anchor: .leading)
                } else {
                    let range = Self.axisRange(for: activeMetric)
                    let metricColor = Self.metricColor(
                        for: activeMetric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    Self.drawAxisLabel(context: &context, text: range.topLabel, color: metricColor, point: CGPoint(x: leftGutter - 4, y: plot.minY + 6), anchor: .trailing)
                    Self.drawAxisLabel(context: &context, text: range.bottomLabel, color: metricColor, point: CGPoint(x: leftGutter - 4, y: plot.maxY - 4), anchor: .trailing)
                }

                // Time axis labels
                let totalSec = Int(maxTimeMs / 1_000.0)
                Self.drawAxisLabel(context: &context, text: "0s", color: mutedColor, point: CGPoint(x: plot.minX, y: plot.maxY + 12), anchor: .leading)
                Self.drawAxisLabel(context: &context, text: "\(totalSec / 2)s", color: mutedColor, point: CGPoint(x: plot.midX, y: plot.maxY + 12), anchor: .center)
                Self.drawAxisLabel(context: &context, text: "\(totalSec)s", color: mutedColor, point: CGPoint(x: plot.maxX, y: plot.maxY + 12), anchor: .trailing)

                guard !pointsSnapshot.isEmpty else { return }

                for metric in visibleMetrics {
                    let seriesColor = Self.metricColor(
                        for: metric,
                        pressure: pressureColor,
                        flow: flowColor,
                        temperature: tempColor,
                        weight: weightColor
                    )
                    Self.drawSeries(
                        metric: metric,
                        points: pointsSnapshot,
                        color: seriesColor,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs,
                        lineWidth: mode == .focusedScale ? 2.8 : 2.2
                    )
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
        }
    }

    private var legendRow: some View {
        HStack(spacing: 14) {
            ForEach(ExtractionChartMetric.allCases) { metric in
                HStack(spacing: 6) {
                    Circle()
                        .fill(color(for: metric))
                        .frame(width: 8, height: 8)
                    Text(label(for: metric))
                        .hoyiTypography(.navBottomLabel, weightOverride: 500)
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
                                .fill(color(for: metric))
                                .frame(width: 8, height: 8)
                            Text(label(for: metric))
                                .hoyiTypography(.navBottomLabel, weightOverride: selected ? 700 : 500)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                        .background(Capsule().fill(selected ? theme.primary : theme.surface))
                        .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    nonisolated private static func drawSeries(
        metric: ExtractionChartMetric,
        points: [ShotPoint],
        color: Color,
        in context: inout GraphicsContext,
        plot: CGRect,
        maxTimeMs: Double,
        lineWidth: CGFloat
    ) {
        var path = Path()
        var hasOpenSegment = false

        for sample in points {
            guard let normalizedY = normalizedValue(for: metric, in: sample) else {
                // Break line across missing scale samples (zero interpolation across gaps).
                hasOpenSegment = false
                continue
            }
            let xRatio = min(max(Double(sample.elapsedMs) / maxTimeMs, 0), 1)
            let clampedY = min(max(normalizedY, 0), 1)
            let pt = CGPoint(
                x: plot.minX + CGFloat(xRatio) * plot.width,
                y: plot.maxY - CGFloat(clampedY) * plot.height
            )
            if !hasOpenSegment {
                path.move(to: pt)
                hasOpenSegment = true
            } else {
                path.addLine(to: pt)
            }
        }

        context.stroke(
            path,
            with: .color(color),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    nonisolated private static func drawAxisLabel(
        context: inout GraphicsContext,
        text: String,
        color: Color,
        point: CGPoint,
        anchor: UnitPoint
    ) {
        context.draw(
            Text(text).font(.system(size: 10, weight: .medium)).foregroundStyle(color),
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
