import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Shared SwiftUI `Canvas` sparkline rendering any normalized `[CurveStageSegment]` via
/// `CurveStageSplinePlanner`. Supports locked semantic pressure/flow/bloom colors:
/// - `.pressureConstant`: solid pressure curve (left axis, `0...12 bar`)
/// - `.pressureFollow`: dashed follow-pressure curve (left axis, `0...12 bar`)
/// - `.flow`: solid flow curve (right axis on hybrid or primary axis on flow-only, `0...10 mL/s`)
/// - `.bloom`: dashed zero-flow soak baseline along `normalizedY == 0`
/// Plus Fritsch–Carlson smooth monotone splines, seamless area fills, C¹ gradient bridges with
/// midpoint handoff dots, dual-unit axes for hybrid curves, non-overlapping stage cut annotations,
/// and optional `SpatialTapGesture` stage selection that never competes with outer `ScrollView` scrolling.
struct CurveStageSparklineView: View {
    let stages: [CurveStageSegment]
    let totalWaterMl: Int
    var showAxes: Bool = false
    var showAreaFill: Bool = false
    var hasFlowFallback: Bool = false
    var selectedStageIndex: Int? = nil
    var highlightedStageIndices: Set<Int> = []
    var onSelectStage: ((Int) -> Void)? = nil

    @Environment(\.hoyiTheme) private var theme

    init(
        stages: [CurveStageSegment],
        totalWaterMl: Int,
        showAxes: Bool = false,
        showAreaFill: Bool = false,
        hasFlowFallback: Bool = false,
        selectedStageIndex: Int? = nil,
        highlightedStageIndices: Set<Int> = [],
        onSelectStage: ((Int) -> Void)? = nil
    ) {
        self.stages = stages
        self.totalWaterMl = totalWaterMl
        self.showAxes = showAxes
        self.showAreaFill = showAreaFill
        self.hasFlowFallback = hasFlowFallback
        self.selectedStageIndex = selectedStageIndex
        self.highlightedStageIndices = highlightedStageIndices
        self.onSelectStage = onSelectStage
    }

    init(
        profile: AdvancedCurveProfile,
        showAxes: Bool = false,
        showAreaFill: Bool = false,
        selectedStageIndex: Int? = nil,
        highlightedStageIndices: Set<Int> = [],
        onSelectStage: ((Int) -> Void)? = nil
    ) {
        self.init(
            stages: CurveStageSplinePlanner.stages(from: profile),
            totalWaterMl: profile.totalSafetyWaterBudgetMl,
            showAxes: showAxes,
            showAreaFill: showAreaFill,
            hasFlowFallback: profile.hasFlow && !profile.hasPressure,
            selectedStageIndex: selectedStageIndex,
            highlightedStageIndices: highlightedStageIndices,
            onSelectStage: onSelectStage
        )
    }

    private var hybridPreview: Bool {
        let hasPressureStage = stages.contains {
            $0.visualKind.isPressure
                && $0.startX.isFinite
                && $0.endX.isFinite
                && $0.normalizedY.isFinite
                && ($0.endX - $0.startX) > 1e-9
        }
        let hasFlowStage = stages.contains {
            $0.visualKind.isFlow
                && $0.startX.isFinite
                && $0.endX.isFinite
                && $0.normalizedY.isFinite
                && ($0.endX - $0.startX) > 1e-9
        }
        return hasPressureStage && hasFlowStage
    }

    private var hasTopLegendContent: Bool {
        hybridPreview
            || stages.contains { $0.visualKind == .pressureFollow || $0.visualKind == .bloom }
    }

    private var effectiveHighlightedIndices: Set<Int> {
        var indices = highlightedStageIndices
        if let selectedStageIndex {
            indices.insert(selectedStageIndex)
        }
        return indices
    }

    static func plotRect(
        for size: CGSize,
        drawAxes: Bool,
        hybridPreview: Bool,
        reserveTopLegend: Bool = false
    ) -> CGRect {
        let leftGutter: CGFloat = drawAxes ? 42 : 3
        let rightGutter: CGFloat = drawAxes ? (hybridPreview ? 44 : 8) : 3
        let topGutter: CGFloat = drawAxes ? ((hybridPreview || reserveTopLegend) ? 18 : 8) : 3
        let bottomGutter: CGFloat = drawAxes ? 18 : 3
        return CGRect(
            x: leftGutter,
            y: topGutter,
            width: max(size.width - leftGutter - rightGutter, 1),
            height: max(size.height - topGutter - bottomGutter, 1)
        )
    }

    var body: some View {
        let isHybrid = hybridPreview
        let reserveLegend = hasTopLegendContent
        if let onSelectStage {
            GeometryReader { proxy in
                sparklineCanvas(hybridPreview: isHybrid, reserveTopLegend: reserveLegend)
                    .contentShape(Rectangle())
                    .gesture(
                        SpatialTapGesture(coordinateSpace: .local)
                            .onEnded { value in
                                let rect = Self.plotRect(
                                    for: proxy.size,
                                    drawAxes: showAxes,
                                    hybridPreview: isHybrid,
                                    reserveTopLegend: reserveLegend
                                )
                                let normalizedX = (Double(value.location.x) - Double(rect.minX)) / max(Double(rect.width), 1.0)
                                if let tappedIndex = CurveStageSplinePlanner.stageIndex(
                                    atNormalizedX: normalizedX,
                                    in: stages
                                ) {
                                    onSelectStage(tappedIndex)
                                }
                            }
                    )
            }
            .accessibilityIdentifier("curve_sparkline_interactive")
        } else {
            sparklineCanvas(hybridPreview: isHybrid, reserveTopLegend: reserveLegend)
        }
    }

    private func sparklineCanvas(hybridPreview: Bool, reserveTopLegend: Bool) -> some View {
        let inputStages = stages
        let waterMl = totalWaterMl
        let drawAxes = showAxes
        let fillArea = showAxes || showAreaFill
        let flowFallback = hasFlowFallback
        let activeIndex = selectedStageIndex
        let activeSet = effectiveHighlightedIndices
        let isDark = theme.isDark
        let gridColor = theme.hairlineColor
        let inkColor = theme.ink
        let mutedColor = theme.muted
        // Locked immutable semantic chart colors (never mutated by brand palette).
        let flowColor = theme.tokens.waterFlow.color
        let pressureColor = theme.pressure
        let bloomColor = isDark
            ? Color(.sRGB, red: 0.62, green: 0.66, blue: 0.72, opacity: 0.90)
            : Color(.sRGB, red: 0.42, green: 0.46, blue: 0.52, opacity: 0.88)
        let surfaceColor = theme.surface
        let stageColors = theme.stageColors

        func color(for kind: CurveStageVisualKind) -> Color {
            switch kind {
            case .pressureConstant, .pressureFollow:
                return pressureColor
            case .flow:
                return flowColor
            case .bloom:
                return bloomColor
            }
        }

        return Canvas { context, size in
            let plotRect = Self.plotRect(
                for: size,
                drawAxes: drawAxes,
                hybridPreview: hybridPreview,
                reserveTopLegend: reserveTopLegend
            )
            let topGutter = plotRect.minY

            let plan = CurveStageSplinePlanner.plan(
                stages: inputStages,
                plotMinX: Double(plotRect.minX),
                plotWidth: Double(plotRect.width),
                plotMinY: Double(plotRect.minY),
                plotHeight: Double(plotRect.height)
            )
            let hasAdvancedAnnotations = plan.stageBoundaries.contains { $0.exitAnnotation != nil }
            let hasFollowPressure = plan.runs.contains { $0.visualKind == .pressureFollow }

            // Pass 0: Optional soft stage highlight band behind grid & spline
            if !activeSet.isEmpty {
                for (index, stage) in inputStages.enumerated() where activeSet.contains(index) {
                    guard stage.startX.isFinite, stage.endX.isFinite else { continue }
                    let start = min(max(stage.startX, 0.0), 1.0)
                    let end = min(max(stage.endX, 0.0), 1.0)
                    guard end - start > 1e-9 else { continue }

                    let bandMinX = plotRect.minX + CGFloat(start) * plotRect.width
                    let bandWidth = max(CGFloat(end - start) * plotRect.width, 4)
                    let bandRect = CGRect(
                        x: bandMinX,
                        y: plotRect.minY,
                        width: bandWidth,
                        height: plotRect.height
                    )
                    let tint = stage.visualKind.isBloom
                        ? bloomColor
                        : (stageColors.isEmpty
                            ? color(for: stage.visualKind)
                            : stageColors[index % stageColors.count])

                    context.fill(
                        Path(roundedRect: bandRect, cornerRadius: 4),
                        with: .color(tint.opacity(isDark ? 0.20 : 0.12))
                    )

                    let topAccent = CGRect(
                        x: bandMinX + 2,
                        y: plotRect.minY,
                        width: max(bandWidth - 4, 2),
                        height: 2.5
                    )
                    context.fill(
                        Path(roundedRect: topAccent, cornerRadius: 1.25),
                        with: .color(tint.opacity(isDark ? 0.90 : 0.75))
                    )
                }
            }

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

                // Vertical dashed stage cut dividers for Schema 4 multi-stage curves
                if hasAdvancedAnnotations && plan.stageBoundaries.count > 1 {
                    for idx in 0..<(plan.stageBoundaries.count - 1) {
                        let cutX = CGFloat(plan.stageBoundaries[idx].endX)
                        var cutPath = Path()
                        cutPath.move(to: CGPoint(x: cutX, y: plotRect.minY))
                        cutPath.addLine(to: CGPoint(x: cutX, y: plotRect.maxY))
                        context.stroke(
                            cutPath,
                            with: .color(gridColor.opacity(isDark ? 0.85 : 0.90)),
                            style: StrokeStyle(lineWidth: 0.7, dash: [2, 2.5])
                        )
                    }
                }

                if plan.isHybrid {
                    let leftColor = pressureColor.opacity(0.85)
                    let rightColor = flowColor.opacity(0.85)

                    // Left Y-axis: Pressure (bar)
                    context.draw(
                        Text(verbatim: "12 bar").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.minY + 4),
                        anchor: .trailing
                    )
                    context.draw(
                        Text(verbatim: "6").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.midY),
                        anchor: .trailing
                    )
                    context.draw(
                        Text(verbatim: "0").font(.system(size: 9, weight: .medium)).foregroundStyle(leftColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.maxY - 2),
                        anchor: .trailing
                    )

                    // Right Y-axis: Flow (mL/s)
                    context.draw(
                        Text(verbatim: "10 mL/s").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.minY + 4),
                        anchor: .leading
                    )
                    context.draw(
                        Text(verbatim: "5").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.midY),
                        anchor: .leading
                    )
                    context.draw(
                        Text(verbatim: "0").font(.system(size: 9, weight: .medium)).foregroundStyle(rightColor),
                        at: CGPoint(x: plotRect.maxX + 5, y: plotRect.maxY - 2),
                        anchor: .leading
                    )
                } else {
                    let isFlowAxis = plan.hasFlow || (!plan.hasPressure && flowFallback)
                    let topLabel = isFlowAxis ? "10 mL/s" : "12 bar"
                    let midLabel = isFlowAxis ? "5" : "6"
                    let axisLabelColor = isFlowAxis ? flowColor.opacity(0.85) : mutedColor
                    context.draw(
                        Text(verbatim: topLabel).font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.minY + 4),
                        anchor: .trailing
                    )
                    context.draw(
                        Text(verbatim: midLabel).font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.midY),
                        anchor: .trailing
                    )
                    context.draw(
                        Text(verbatim: "0").font(.system(size: 9, weight: .medium)).foregroundStyle(axisLabelColor),
                        at: CGPoint(x: plotRect.minX - 5, y: plotRect.maxY - 2),
                        anchor: .trailing
                    )
                }

                // Compact top inline legend (bar / follow dashed / mL/s / bloom)
                if reserveTopLegend && plotRect.width >= 120 {
                    drawTopInlineLegend(
                        context: &context,
                        plotRect: plotRect,
                        legendY: topGutter * 0.45,
                        hasPressure: plan.hasPressure,
                        hasFollowPressure: hasFollowPressure,
                        hasFlow: plan.hasFlow,
                        hasBloom: plan.hasBloom,
                        pressureColor: pressureColor,
                        flowColor: flowColor,
                        bloomColor: bloomColor,
                        mutedColor: mutedColor
                    )
                }

                // Bottom X-axis labels: stage cut annotations for Schema 4 or classic water range
                if hasAdvancedAnnotations {
                    drawStageCutAnnotations(
                        context: &context,
                        boundaries: plan.stageBoundaries,
                        plotRect: plotRect,
                        activeIndex: activeIndex,
                        inkColor: inkColor,
                        mutedColor: mutedColor,
                        colorForKind: color
                    )
                } else {
                    context.draw(
                        Text(verbatim: "0 ml").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                        at: CGPoint(x: plotRect.minX, y: plotRect.maxY + 10),
                        anchor: .leading
                    )
                    context.draw(
                        Text(verbatim: "\(waterMl) ml").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                        at: CGPoint(x: plotRect.maxX, y: plotRect.maxY + 10),
                        anchor: .trailing
                    )
                }
            }

            guard !plan.runs.isEmpty else { return }

            let topFillAlpha: Double = isDark ? 0.20 : 0.13
            let bottomFillAlpha: Double = 0.01
            let strokeWidth: CGFloat = drawAxes ? 2.6 : 2.0
            let bloomBaselineOffset: Double = 1.5

            // Pass 1: Seamless area fills (runs + hybrid transition bridges; skip zero-flow bloom)
            if fillArea {
                for run in plan.runs where !run.visualKind.isBloom {
                    guard let first = run.cubics.first, let last = run.cubics.last else { continue }
                    let fillColor = color(for: run.visualKind)
                    let runTopAlpha = run.visualKind == .pressureFollow ? topFillAlpha * 0.72 : topFillAlpha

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
                        fillColor.opacity(runTopAlpha),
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

                for bridge in plan.bridges where !(bridge.fromVisualKind.isBloom && bridge.toVisualKind.isBloom) {
                    let seg = bridge.segment
                    let fromColor = bridge.fromVisualKind.isBloom
                        ? color(for: bridge.toVisualKind).opacity(0.0)
                        : color(for: bridge.fromVisualKind).opacity(topFillAlpha)
                    let toColor = bridge.toVisualKind.isBloom
                        ? color(for: bridge.fromVisualKind).opacity(0.0)
                        : color(for: bridge.toVisualKind).opacity(topFillAlpha)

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
                        let horizGradient = Gradient(colors: [fromColor, toColor])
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

            // Pass 2: Same-mode spline strokes (solid constant pressure / dashed follow / solid flow / dashed bloom baseline)
            for run in plan.runs {
                guard let first = run.cubics.first else { continue }
                let strokeColor = color(for: run.visualKind)
                let yLift = run.visualKind.isBloom ? bloomBaselineOffset : 0.0

                var strokePath = Path()
                strokePath.move(to: CGPoint(x: first.start.x, y: first.start.y - yLift))
                for cubic in run.cubics {
                    strokePath.addCurve(
                        to: CGPoint(x: cubic.end.x, y: cubic.end.y - yLift),
                        control1: CGPoint(x: cubic.control1.x, y: cubic.control1.y - yLift),
                        control2: CGPoint(x: cubic.control2.x, y: cubic.control2.y - yLift)
                    )
                }

                let style: StrokeStyle
                switch run.visualKind {
                case .pressureConstant, .flow:
                    style = StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)
                case .pressureFollow:
                    style = StrokeStyle(
                        lineWidth: strokeWidth,
                        lineCap: .round,
                        lineJoin: .round,
                        dash: drawAxes ? [6, 3.5] : [4, 2.5]
                    )
                case .bloom:
                    style = StrokeStyle(
                        lineWidth: max(strokeWidth - 0.3, 1.8),
                        lineCap: .round,
                        dash: drawAxes ? [4, 3.5] : [3, 2.5]
                    )
                }

                context.stroke(
                    strokePath,
                    with: .color(strokeColor),
                    style: style
                )
            }

            // Pass 3: Hybrid gradient S-curve bridges + midpoint handoff dots
            for bridge in plan.bridges {
                let seg = bridge.segment
                let fromColor = color(for: bridge.fromVisualKind)
                let toColor = color(for: bridge.toVisualKind)
                let fromLift = bridge.fromVisualKind.isBloom ? bloomBaselineOffset : 0.0
                let toLift = bridge.toVisualKind.isBloom ? bloomBaselineOffset : 0.0

                let startPt = CGPoint(x: seg.start.x, y: seg.start.y - fromLift)
                let c1Pt = CGPoint(x: seg.control1.x, y: seg.control1.y - fromLift)
                let c2Pt = CGPoint(x: seg.control2.x, y: seg.control2.y - toLift)
                let endPt = CGPoint(x: seg.end.x, y: seg.end.y - toLift)

                var bridgePath = Path()
                bridgePath.move(to: startPt)
                bridgePath.addCurve(to: endPt, control1: c1Pt, control2: c2Pt)

                let bridgeStyle: StrokeStyle = (bridge.fromVisualKind.isBloom || bridge.toVisualKind.isBloom)
                    ? StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round, dash: [4, 3])
                    : StrokeStyle(lineWidth: strokeWidth, lineCap: .round, lineJoin: .round)

                context.stroke(
                    bridgePath,
                    with: .linearGradient(
                        Gradient(colors: [fromColor, toColor]),
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    style: bridgeStyle
                )

                let center = CGPoint(
                    x: bridge.handoffPoint.x,
                    y: bridge.handoffPoint.y - (fromLift + toLift) * 0.5
                )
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

            // Pass 4: Active selected stage indicator marker on the curve plateau
            if let activeIndex, inputStages.indices.contains(activeIndex) {
                let stage = inputStages[activeIndex]
                if stage.startX.isFinite && stage.endX.isFinite && stage.normalizedY.isFinite {
                    let start = min(max(stage.startX, 0.0), 1.0)
                    let end = min(max(stage.endX, 0.0), 1.0)
                    let normY = stage.visualKind.isBloom ? 0.0 : min(max(stage.normalizedY, 0.0), 1.0)
                    if end - start > 1e-9 {
                        let midX = plotRect.minX + CGFloat((start + end) * 0.5) * plotRect.width
                        let yLift = stage.visualKind.isBloom ? CGFloat(bloomBaselineOffset) : 0
                        let pointY = plotRect.maxY - CGFloat(normY) * plotRect.height - yLift
                        let markerColor = color(for: stage.visualKind)
                        let haloR: CGFloat = drawAxes ? 7.5 : 5.0
                        let dotR: CGFloat = drawAxes ? 4.2 : 3.0

                        context.fill(
                            Path(ellipseIn: CGRect(
                                x: midX - haloR,
                                y: pointY - haloR,
                                width: haloR * 2,
                                height: haloR * 2
                            )),
                            with: .color(markerColor.opacity(isDark ? 0.34 : 0.22))
                        )
                        let dotPath = Path(ellipseIn: CGRect(
                            x: midX - dotR,
                            y: pointY - dotR,
                            width: dotR * 2,
                            height: dotR * 2
                        ))
                        context.fill(dotPath, with: .color(markerColor))
                        context.stroke(
                            dotPath,
                            with: .color(surfaceColor),
                            style: StrokeStyle(lineWidth: 1.4)
                        )
                    }
                }
            }
        }
    }

    private func drawTopInlineLegend(
        context: inout GraphicsContext,
        plotRect: CGRect,
        legendY: CGFloat,
        hasPressure: Bool,
        hasFollowPressure: Bool,
        hasFlow: Bool,
        hasBloom: Bool,
        pressureColor: Color,
        flowColor: Color,
        bloomColor: Color,
        mutedColor: Color
    ) {
        struct LegendToken {
            let label: String
            let color: Color
            let dashed: Bool
            let width: CGFloat
        }

        var items: [LegendToken] = []
        if hasPressure {
            items.append(LegendToken(
                label: hasFollowPressure ? "bar (--)" : "bar",
                color: pressureColor,
                dashed: hasFollowPressure,
                width: hasFollowPressure ? 52 : 32
            ))
        }
        if hasFlow {
            items.append(LegendToken(
                label: "mL/s",
                color: flowColor,
                dashed: false,
                width: 40
            ))
        }
        if hasBloom {
            items.append(LegendToken(
                label: "0",
                color: bloomColor,
                dashed: true,
                width: 26
            ))
        }
        guard !items.isEmpty else { return }

        let spacing: CGFloat = 10
        let totalWidth = items.reduce(CGFloat(0)) { $0 + $1.width } + spacing * CGFloat(max(items.count - 1, 0))
        var cursorX = max(plotRect.minX, plotRect.midX - totalWidth * 0.5)

        for (idx, item) in items.enumerated() {
            if idx > 0 {
                context.draw(
                    Text(verbatim: "·").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: cursorX - spacing * 0.5, y: legendY),
                    anchor: .center
                )
            }
            var sample = Path()
            sample.move(to: CGPoint(x: cursorX, y: legendY))
            sample.addLine(to: CGPoint(x: cursorX + 10, y: legendY))
            let style = item.dashed
                ? StrokeStyle(lineWidth: 2, lineCap: .round, dash: [3, 2])
                : StrokeStyle(lineWidth: 2, lineCap: .round)
            context.stroke(sample, with: .color(item.color), style: style)

            context.draw(
                Text(verbatim: item.label)
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(item.color.opacity(0.90)),
                at: CGPoint(x: cursorX + 13, y: legendY),
                anchor: .leading
            )
            cursorX += item.width + spacing
        }
    }

    private func drawStageCutAnnotations(
        context: inout GraphicsContext,
        boundaries: [CurveStageBoundaryAnnotation],
        plotRect: CGRect,
        activeIndex: Int?,
        inkColor: Color,
        mutedColor: Color,
        colorForKind: (CurveStageVisualKind) -> Color
    ) {
        let annotated = boundaries.compactMap { b -> (index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind)? in
            guard let exit = b.exitAnnotation else { return nil }
            return (index: b.stageIndex, x: CGFloat(b.midX), text: exit.compactLabel, kind: b.visualKind)
        }
        guard !annotated.isEmpty else { return }

        let minGap: CGFloat = 38
        var occupiedRanges: [(minX: CGFloat, maxX: CGFloat)] = []
        var toDraw: [(index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind, isSelected: Bool)] = []

        func tryPlace(_ item: (index: Int, x: CGFloat, text: String, kind: CurveStageVisualKind), isSelected: Bool) {
            let clampedX = min(max(item.x, plotRect.minX + 14), plotRect.maxX - 14)
            let halfWidth = max(CGFloat(item.text.count) * 3.1 + 4, minGap * 0.45)
            let candidate = (minX: clampedX - halfWidth, maxX: clampedX + halfWidth)
            let overlaps = occupiedRanges.contains { existing in
                !(candidate.maxX < existing.minX || candidate.minX > existing.maxX)
            }
            guard !overlaps else { return }
            occupiedRanges.append(candidate)
            toDraw.append((index: item.index, x: clampedX, text: item.text, kind: item.kind, isSelected: isSelected))
        }

        // Priority 1: Active selected stage always wins placement
        if let activeIndex, let activeItem = annotated.first(where: { $0.index == activeIndex }) {
            tryPlace(activeItem, isSelected: true)
        }
        // Priority 2: Final stage cut (target weight / end marker)
        if let lastItem = annotated.last, lastItem.index != activeIndex {
            tryPlace(lastItem, isSelected: false)
        }
        // Priority 3: First stage and intermediate stages left-to-right without overlap
        for item in annotated where item.index != activeIndex && item.index != annotated.last?.index {
            tryPlace(item, isSelected: false)
        }

        let labelY = plotRect.maxY + 10
        for item in toDraw {
            let labelColor: Color = item.isSelected ? colorForKind(item.kind) : mutedColor
            context.draw(
                Text(verbatim: item.text)
                    .font(.system(size: 9, weight: item.isSelected ? .bold : .medium))
                    .foregroundStyle(item.isSelected ? (item.kind.isBloom ? inkColor : labelColor) : labelColor),
                at: CGPoint(x: item.x, y: labelY),
                anchor: .center
            )
        }
    }
}
