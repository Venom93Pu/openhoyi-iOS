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
        VStack(alignment: .leading, spacing: 8) {
            if axisMode == .focusedScale {
                focusedMetricSelector
            } else {
                legendRow
            }

            Canvas(rendersAsynchronously: true) { context, size in
                let leftGutter: CGFloat = axisMode == .allScales ? 42 : 38
                let rightGutter: CGFloat = axisMode == .allScales ? 42 : 12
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
                    context.stroke(grid, with: .color(theme.border), lineWidth: 0.75)
                }

                // Plot border
                context.stroke(Path(plot), with: .color(theme.border), lineWidth: 1)

                let maxTimeMs = max(Double(points.last?.elapsedMs ?? 0), 30_000.0)
                let visibleMetrics: [ExtractionChartMetric] = axisMode == .allScales
                    ? ExtractionChartMetric.allCases
                    : [focusedMetric]

                // Y-axis tick labels
                if axisMode == .allScales {
                    drawAxisLabel(context: &context, text: "12 bar", color: theme.pressure, point: CGPoint(x: leftGutter - 4, y: plot.minY + 6), anchor: .trailing)
                    drawAxisLabel(context: &context, text: "0 bar", color: theme.pressure, point: CGPoint(x: leftGutter - 4, y: plot.maxY - 4), anchor: .trailing)
                    drawAxisLabel(context: &context, text: "60 g", color: theme.weight, point: CGPoint(x: plot.maxX + 4, y: plot.minY + 6), anchor: .leading)
                    drawAxisLabel(context: &context, text: "0 g", color: theme.weight, point: CGPoint(x: plot.maxX + 4, y: plot.maxY - 4), anchor: .leading)
                } else {
                    let range = axisRange(for: focusedMetric)
                    let color = color(for: focusedMetric)
                    drawAxisLabel(context: &context, text: range.topLabel, color: color, point: CGPoint(x: leftGutter - 4, y: plot.minY + 6), anchor: .trailing)
                    drawAxisLabel(context: &context, text: range.bottomLabel, color: color, point: CGPoint(x: leftGutter - 4, y: plot.maxY - 4), anchor: .trailing)
                }

                // Time axis labels
                let totalSec = Int(maxTimeMs / 1_000.0)
                drawAxisLabel(context: &context, text: "0s", color: theme.muted, point: CGPoint(x: plot.minX, y: plot.maxY + 12), anchor: .leading)
                drawAxisLabel(context: &context, text: "\(totalSec / 2)s", color: theme.muted, point: CGPoint(x: plot.midX, y: plot.maxY + 12), anchor: .center)
                drawAxisLabel(context: &context, text: "\(totalSec)s", color: theme.muted, point: CGPoint(x: plot.maxX, y: plot.maxY + 12), anchor: .trailing)

                guard !points.isEmpty else { return }

                for metric in visibleMetrics {
                    drawSeries(
                        metric: metric,
                        in: &context,
                        plot: plot,
                        maxTimeMs: maxTimeMs,
                        lineWidth: axisMode == .focusedScale ? 2.8 : 2.2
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

    private func drawSeries(
        metric: ExtractionChartMetric,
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
            with: .color(color(for: metric)),
            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)
        )
    }

    private func drawAxisLabel(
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

    private func normalizedValue(for metric: ExtractionChartMetric, in point: ShotPoint) -> Double? {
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

    private func axisRange(for metric: ExtractionChartMetric) -> (topLabel: String, bottomLabel: String) {
        switch metric {
        case .pressure: return ("12 bar", "0")
        case .flow: return ("10 ml/s", "0")
        case .temperature: return ("105°C", "70°C")
        case .weight: return ("60 g", "0 g")
        }
    }

    private func color(for metric: ExtractionChartMetric) -> Color {
        switch metric {
        case .pressure: return theme.pressure
        case .flow: return theme.flow
        case .temperature: return theme.temperature
        case .weight: return theme.weight
        }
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
