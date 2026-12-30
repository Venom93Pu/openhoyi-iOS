import HoyiPresentation
import SwiftUI

/// Shared SwiftUI `Canvas` sparkline rendering any normalized `[CurveStageSegment]` via
/// `CurveStageSplinePlanner`. Supports locked semantic pressure/flow colors, Fritsch–Carlson
/// smooth monotone splines, seamless area fills, C¹ pressure↔flow gradient bridges with midpoint
/// handoff markers, and dual-unit axes (`12 bar` + `10 ml/s`) for hybrid curves.
struct CurveStageSparklineView: View {
    let stages: [CurveStageSegment]
    let totalWaterMl: Int
    var showAxes: Bool = false
    var showAreaFill: Bool = false
    var hasFlowFallback: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let inputStages = stages
        let waterMl = totalWaterMl
        let drawAxes = showAxes
        let fillArea = showAxes || showAreaFill
        let flowFallback = hasFlowFallback
        let isDark = theme.isDark
        let gridColor = theme.hairlineColor
        let mutedColor = theme.muted
        let flowColor = theme.tokens.waterFlow.color
        let pressureColor = theme.pressure
        let surfaceColor = theme.surface

        let hasPressureStage = inputStages.contains {
            !$0.isFlow && $0.startX.isFinite && $0.endX.isFinite && $0.normalizedY.isFinite && ($0.endX - $0.startX) > 1e-9
        }
        let hasFlowStage = inputStages.contains {
            $0.isFlow && $0.startX.isFinite && $0.endX.isFinite && $0.normalizedY.isFinite && ($0.endX - $0.startX) > 1e-9
        }
        let hybridPreview = hasPressureStage && hasFlowStage

        Canvas { context, size in
            let leftGutter: CGFloat = drawAxes ? 42 : 3
            let rightGutter: CGFloat = drawAxes ? (hybridPreview ? 42 : 8) : 3
            let topGutter: CGFloat = drawAxes ? (hybridPreview ? 18 : 8) : 3
            let bottomGutter: CGFloat = drawAxes ? 18 : 3
            let plotRect = CGRect(
                x: leftGutter,
                y: topGutter,
                width: max(size.width - leftGutter - rightGutter, 1),
                height: max(size.height - topGutter - bottomGutter, 1)
            )

            let plan = CurveStageSplinePlanner.plan(
                stages: inputStages,
                plotMinX: Double(plotRect.minX),
                plotWidth: Double(plotRect.width),
                plotMinY: Double(plotRect.minY),
                plotHeight: Double(plotRect.height)
            )

            if drawAxes {
                for step in 0...2 {
                    let y = plotRect.minY + plotRect.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plotRect.minX, y: y))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    let style = step == 2
                        ? StrokeStyle(lineWidth: 0.75)
                        : StrokeStyle(lineWidth: 0.65, dash: [3, 3])
                    context.stroke(grid, with: .color(gridColor), style: style)
                }

                if plan.isHybrid {
                    let leftColor = pressureColor.opacity(0.85)
                    let rightColor = flowColor.opacity(0.85)

                    // Left Y-axis: Pressure (bar)
                    context.draw(
                        Text("12 bar").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.minY + 4),
                        anchor: .trailing
                    )
                    context.draw(
                        Text("6").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.midY),
                        anchor: .trailing
                    )
                    context.draw(
                        Text("0").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.maxY - 2),
                        anchor: .trailing
                    )

                    // Right Y-axis: Flow (mL/s)
                    context.draw(
                        Text("10 mL/s").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.minY + 4),
                        anchor: .leading
                    )
                    context.draw(
                        Text("5").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.midY),
                        anchor: .leading
                    )
                    context.draw(
                        Text("0").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.maxY - 2),
                        anchor: .leading
                    )

                    // Subtle centered top inline legend dots (bar · mL/s)
                    let legendY = topGutter * 0.45
                    let dotRadius: CGFloat = 2.5
                    let midX = plotRect.midX
                    let barDotCenter = CGPoint(x: midX - 38, y: legendY)
                    let flowDotCenter = CGPoint(x: midX + 5, y: legendY)

                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: barDotCenter.x - dotRadius,
                            y: barDotCenter.y - dotRadius,
                            width: dotRadius * 2,
                            height: dotRadius * 2
                        )),
                        with: .color(pressureColor)
                    )
                    context.draw(
                        Text("bar").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: barDotCenter.x + 5, y: legendY),
                        anchor: .leading
                    )
                    context.draw(
                        Text("·").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                        at: CGPoint(x: midX - 5, y: legendY),
                        anchor: .center
                    )
                    context.fill(
                        Path(ellipseIn: CGRect(
                            x: flowDotCenter.x - dotRadius,
                            y: flowDotCenter.y - dotRadius,
                            width: dotRadius * 2,
                            height: dotRadius * 2
                        )),
                        with: .color(flowColor)
                    )
                    context.draw(
                        Text("mL/s").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: flowDotCenter.x + 5, y: legendY),
                        anchor: .leading
                    )
                } else {
                    let isFlowAxis = plan.hasFlow || (!plan.hasPressure && flowFallback)
                    let topLabel = isFlowAxis ? "10 mL/s" : "12 bar"
                    let midLabel = isFlowAxis ? "5" : "6"
                    let axisLabelColor = isFlowAxis ? flowColor.opacity(0.85) : mutedColor
                    context.draw(
                        Text(topLabel).font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.minY + 4),
                        anchor: .trailing
                    )
                    context.draw(
                        Text(midLabel).font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.midY),
                        anchor: .trailing
                    )
                    context.draw(
                        Text("0").font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.maxY - 2),
                        anchor: .trailing
                    )
                }

                context.draw(
                    Text("0 ml").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plotRect.minX, y: plotRect.maxY + 10),
                    anchor: .leading
                )
                context.draw(
                    Text("\(waterMl) ml").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plotRect.maxX, y: plotRect.maxY + 10),
                    anchor: .trailing
                )
            }

            guard !plan.runs.isEmpty else { return }

            let topFillAlpha: Double = isDark ? 0.20 : 0.13
            let bottomFillAlpha: Double = 0.01
            let strokeWidth: CGFloat = drawAxes ? 2.6 : 2.0

            // Pass 1: Seamless area fills (runs + hybrid transition bridges)
            if fillArea {
                for run in plan.runs {
                    guard let first = run.cubics.first, let last = run.cubics.last else { continue }
                    let fillColor = run.isFlow ? flowColor : pressureColor

                    var fillPath = Path()
                    fillPath.move(to: CGPoint(x: first.start.x, y: Double(plotRect.maxY)))
                    fillPath.addLine(to: CGPoint(x: first.start.x, y: first.start.y))
                    for cubic in run.cubics {
                        fillPath.addCurve(
                            to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                            control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                            control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                        )
                    }
                    fillPath.addLine(to: CGPoint(x: last.end.x, y: Double(plotRect.maxY)))
                    fillPath.closeSubpath()

                    let gradient = Gradient(colors: [
                        fillColor.opacity(topFillAlpha),
                        fillColor.opacity(bottomFillAlpha)
                    ])
                    context.fill(
                        fillPath,
                        with: .linearGradient(
                            gradient,
                            startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                            endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                        )
                    )
                }

                for bridge in plan.bridges {
                    let seg = bridge.segment
                    let fromColor = bridge.fromIsFlow ? flowColor : pressureColor
                    let toColor = bridge.toIsFlow ? flowColor : pressureColor

                    var bridgeFillPath = Path()
                    bridgeFillPath.move(to: CGPoint(x: seg.start.x, y: Double(plotRect.maxY)))
                    bridgeFillPath.addLine(to: CGPoint(x: seg.start.x, y: seg.start.y))
                    bridgeFillPath.addCurve(
                        to: CGPoint(x: seg.end.x, y: seg.end.y),
                        control1: CGPoint(x: seg.control1.x, y: seg.control1.y),
                        control2: CGPoint(x: seg.control2.x, y: seg.control2.y)
                    )
                    bridgeFillPath.addLine(to: CGPoint(x: seg.end.x, y: Double(plotRect.maxY)))
                    bridgeFillPath.closeSubpath()

                    let endX = max(seg.end.x, seg.start.x + 1.0)
                    let bottomMaskRatio = bottomFillAlpha / topFillAlpha

                    context.drawLayer { layer in
                        layer.clip(to: bridgeFillPath)
                        let horizGradient = Gradient(colors: [
                            fromColor.opacity(topFillAlpha),
                            toColor.opacity(topFillAlpha)
                        ])
                        layer.fill(
                            Path(plotRect),
                            with: .linearGradient(
                                horizGradient,
                                startPoint: CGPoint(x: seg.start.x, y: Double(plotRect.minY)),
                                endPoint: CGPoint(x: endX, y: Double(plotRect.minY))
                            )
                        )
                        layer.blendMode = .destinationIn
                        let verticalMask = Gradient(colors: [
                            Color.white.opacity(1.0),
                            Color.white.opacity(bottomMaskRatio)
                        ])
                        layer.fill(
                            Path(plotRect),
                            with: .linearGradient(
                                verticalMask,
                                startPoint: CGPoint(x: plotRect.midX, y: plotRect.minY),
                                endPoint: CGPoint(x: plotRect.midX, y: plotRect.maxY)
                            )
                        )
                    }
                }
            }

            // Pass 2: Same-mode spline strokes
            for run in plan.runs {
                guard let first = run.cubics.first else { continue }
                let strokeColor = run.isFlow ? flowColor : pressureColor

                var strokePath = Path()
                strokePath.move(to: CGPoint(x: first.start.x, y: first.start.y))
                for cubic in run.cubics {
                    strokePath.addCurve(
                        to: CGPoint(x: cubic.end.x, y: cubic.end.y),
                        control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y),
                        control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y)
                    )
                }

                context.stroke(
                    strokePath,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                )
            }

            // Pass 3: Hybrid gradient S-curve bridges + midpoint handoff dots
            for bridge in plan.bridges {
                let seg = bridge.segment
                let fromColor = bridge.fromIsFlow ? flowColor : pressureColor
                let toColor = bridge.toIsFlow ? flowColor : pressureColor

                var bridgePath = Path()
                bridgePath.move(to: CGPoint(x: seg.start.x, y: seg.start.y))
                bridgePath.addCurve(
                    to: CGPoint(x: seg.end.x, y: seg.end.y),
                    control1: CGPoint(x: seg.control1.x, y: seg.control1.y),
                    control2: CGPoint(x: seg.control2.x, y: seg.control2.y)
                )

                let startPt = CGPoint(x: seg.start.x, y: seg.start.y)
                let endPt = CGPoint(x: seg.end.x, y: seg.end.y)
                context.stroke(
                    bridgePath,
                    with: .linearGradient(
                        Gradient(colors: [fromColor, toColor]),
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    style: StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                )

                let center = CGPoint(x: bridge.handoffPoint.x, y: bridge.handoffPoint.y)
                let dotRadius: CGFloat = drawAxes ? 3.5 : 2.2
                let haloRadius: CGFloat = dotRadius + (drawAxes ? 2.6 : 1.5)

                let haloRect = CGRect(
                    x: center.x - haloRadius,
                    y: center.y - haloRadius,
                    width: haloRadius * 2,
                    height: haloRadius * 2
                )
                context.fill(
                    Path(ellipseIn: haloRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            fromColor.opacity(isDark ? 0.30 : 0.22),
                            toColor.opacity(isDark ? 0.30 : 0.22)
                        ]),
                        startPoint: CGPoint(x: haloRect.minX, y: center.y),
                        endPoint: CGPoint(x: haloRect.maxX, y: center.y)
                    )
                )

                let dotRect = CGRect(
                    x: center.x - dotRadius,
                    y: center.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                let dotPath = Path(ellipseIn: dotRect)
                context.fill(
                    dotPath,
                    with: .linearGradient(
                        Gradient(colors: [fromColor, toColor]),
                        startPoint: CGPoint(x: dotRect.minX, y: center.y),
                        endPoint: CGPoint(x: dotRect.maxX, y: center.y)
                    )
                )
                if drawAxes {
                    context.stroke(
                        dotPath,
                        with: .color(surfaceColor.opacity(0.9)),
                        style: StrokeStyle(lineWidth: 0.9)
                    )
                }
            }
        }
    }
}
