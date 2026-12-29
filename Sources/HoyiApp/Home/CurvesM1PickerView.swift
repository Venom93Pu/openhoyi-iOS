import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// M1 factory curve browser & picker covering all 100 bundled curves, stage sparkline,
/// `FactoryWireProof` verification badge, active selection, and quick slots 1–5.
struct CurvesM1PickerView: View {
    @Bindable var store: AppShellStore
    let decision: TaskLayoutDecision

    @State private var searchQuery: String = ""
    @State private var selectedCategory: String = "all"
    @State private var inspectedCurveId: String?

    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    private let categories: [(id: String, key: String)] = [
        ("all", "curve_category_all"),
        ("dark", "curve_category_dark"),
        ("medium", "curve_category_medium"),
        ("light", "curve_category_light"),
        ("super", "curve_category_super"),
    ]

    private var allCurves: [FactoryCurve] {
        store.factoryCurveCatalog?.curves ?? []
    }

    private var filteredCurves: [FactoryCurve] {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allCurves.filter { curve in
            if selectedCategory != "all" && curve.category != selectedCategory {
                return false
            }
            if trimmed.isEmpty { return true }
            return curve.name.lowercased().contains(trimmed)
                || curve.id.lowercased().contains(trimmed)
                || curve.tips.lowercased().contains(trimmed)
        }
    }

    private var inspectedCurve: FactoryCurve? {
        if let inspectedCurveId, let curve = store.factoryCurveCatalog?.curve(id: inspectedCurveId) {
            return curve
        }
        return store.activeCurve ?? filteredCurves.first
    }

    var body: some View {
        Group {
            if decision.twoPaneAllowed {
                HStack(alignment: .top, spacing: 16) {
                    listPane
                        .frame(maxWidth: .infinity)
                    detailPane
                        .frame(maxWidth: .infinity)
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if inspectedCurve != nil {
                            detailPane
                        }
                        listPane
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                }
            }
        }
    }

    private var listPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(strings("ui_curves"))
                    .hoyiTypography(.title)
                    .foregroundStyle(theme.ink)
                Spacer()
                Text("\(filteredCurves.count)/\(allCurves.count)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                    .monospacedDigit()
            }

            // Search input (preserved across font-size changes & Split View resizes)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(theme.muted)
                TextField(strings("curve_search_hint"), text: $searchQuery)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("curve_search_field")
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(theme.muted)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

            // Category filter pills
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categories, id: \.id) { category in
                        let selected = selectedCategory == category.id
                        Button {
                            selectedCategory = category.id
                        } label: {
                            Text(strings(category.key))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                .padding(.horizontal, 14)
                                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                .background(Capsule().fill(selected ? theme.primary : theme.surface))
                                .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if decision.twoPaneAllowed {
                ScrollView {
                    curveListRows
                }
            } else {
                curveListRows
            }
        }
    }

    private var curveListRows: some View {
        LazyVStack(spacing: 8) {
            ForEach(filteredCurves, id: \.id) { curve in
                let isActive = store.activeCurveId == curve.id
                let isInspected = inspectedCurve?.id == curve.id
                let assignedSlots = (1...5).filter { store.quickSlotCurveIds[$0] == curve.id }

                Button {
                    inspectedCurveId = curve.id
                } label: {
                    HStack(spacing: 12) {
                        FactoryCurveSparklineView(curve: curve)
                            .frame(width: 68, height: 40)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(curve.name)
                                    .hoyiTypography(.action, weightOverride: isActive ? 700 : 500)
                                    .foregroundStyle(theme.ink)
                                    .lineLimit(1)
                                if isActive {
                                    Text(strings.bi("当前", "Active"))
                                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                        .foregroundStyle(theme.onPrimary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(theme.primary))
                                }
                            }
                            Text("\(curve.temperatureC)°C · \(curve.flowMl) ml · \(curve.segmentCount)\(strings.bi("段", " stg"))")
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if !assignedSlots.isEmpty {
                            Text(assignedSlots.map { "S\($0)" }.joined(separator: " "))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(theme.selected))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(isInspected ? theme.selected : theme.surface))
                    .overlay(
                        RoundedRectangle(cornerRadius: theme.cardRadius)
                            .stroke(isInspected ? theme.primary : theme.border, lineWidth: isInspected ? 1.5 : 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("curve_row_\(curve.id)")
            }
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        if let curve = inspectedCurve {
            let proofPassed = store.isWireProofValid(for: curve, scaleConnected: false, slot: 7)
            let isActive = store.activeCurveId == curve.id

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(curve.name)
                            .hoyiTypography(.title)
                            .foregroundStyle(theme.ink)

                        Text("\(curve.id) · \(curve.category.uppercased())")
                            .hoyiTypography(.auxiliary)
                            .foregroundStyle(theme.muted)

                        // FactoryWireProof verification badge
                        HStack(spacing: 6) {
                            Image(systemName: proofPassed ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(proofPassed ? theme.success : theme.alarm)
                            Text(proofPassed
                                ? strings("curve_details_proof_available")
                                : strings.bi("报文校验未通过", "Wire proof check failed"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.selected))
                    }

                    // Large stage sparkline
                    FactoryCurveSparklineView(curve: curve, showAxes: true)
                        .frame(maxWidth: .infinity)
                        .frame(height: 150)
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.page))
                        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))

                    // Parameter summary chips
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], spacing: 8) {
                        paramTile(label: strings("task_chart_temperature"), value: "\(curve.temperatureC) °C", color: theme.temperature)
                        paramTile(label: strings.bi("总水量", "Water"), value: "\(curve.flowMl) ml", color: theme.water)
                        paramTile(label: strings.bi("预浸泡", "Preinfusion"), value: "\(curve.preinfusionSeconds) s", color: theme.flow)
                        paramTile(label: strings.bi("目标重量", "Target Wt"), value: curve.weightTenthsGram > 0 ? String(format: "%.1f g", Double(curve.weightTenthsGram) / 10.0) : "—", color: theme.weight)
                    }

                    if !curve.tips.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(curve.tips)
                            .hoyiTypography(.body)
                            .foregroundStyle(theme.muted)
                    }

                    // Stage breakdown
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(0..<min(max(curve.segmentCount, 1), 4), id: \.self) { index in
                            let stageColor = theme.stageColors[index % theme.stageColors.count]
                            let isFlow = curve.variableFlowLogic && index > 0
                            let unit = isFlow ? "ml/s" : "bar"
                            let targetValue = String(format: "%.1f %@", Double(curve.targets[index]) / 10.0, unit)
                            HStack {
                                Circle().fill(stageColor).frame(width: 8, height: 8)
                                Text(strings.bi("阶段 \(index + 1)", "Stage \(index + 1)"))
                                    .hoyiTypography(.auxiliary, weightOverride: 500)
                                    .foregroundStyle(theme.ink)
                                Spacer()
                                Text("\(targetValue) · \(curve.segmentFlowMl[index]) ml")
                                    .hoyiTypography(.auxiliary)
                                    .foregroundStyle(theme.muted)
                                    .monospacedDigit()
                            }
                        }
                    }

                    // Primary Select Active Curve action
                    Button {
                        Task { await store.selectActiveCurve(curve.id) }
                    } label: {
                        Text(isActive ? strings.bi("已设为当前冲煮曲线", "Selected as Active Curve") : strings("home_curve_select"))
                            .hoyiTypography(.action, weightOverride: 700)
                            .foregroundStyle(isActive ? theme.ink : theme.onPrimary)
                            .frame(maxWidth: .infinity)
                            .hoyiPrimaryTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(isActive ? theme.selected : theme.primary))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("curve_select_active_button")

                    // Quick Slots 1–5 assignment
                    VStack(alignment: .leading, spacing: 8) {
                        Text(strings("curve_assign_slot"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.muted)

                        HStack(spacing: 8) {
                            ForEach(1...5, id: \.self) { slot in
                                let assignedHere = store.quickSlotCurveIds[slot] == curve.id
                                Button {
                                    Task { await store.assignCurve(curve.id, toSlot: slot) }
                                } label: {
                                    Text("\(slot)")
                                        .hoyiTypography(.action, weightOverride: assignedHere ? 700 : 500)
                                        .foregroundStyle(assignedHere ? theme.onPrimary : theme.ink)
                                        .frame(maxWidth: .infinity)
                                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                                        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(assignedHere ? theme.primary : theme.surface))
                                        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(assignedHere ? theme.primary : theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(strings("curve_choose_slot")) \(slot)")
                            }
                        }
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
                .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
            }
        }
    }

    private func paramTile(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(color)
            Text(value)
                .hoyiTypography(.compactMetric, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
        .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
    }
}

/// Pure SwiftUI `Canvas` sparkline rendering factory curve stages using locked semantic colors.
struct FactoryCurveSparklineView: View {
    let curve: FactoryCurve
    var showAxes: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let planned = FactoryCurveSparklinePlanner.points(for: curve)
        let drawAxes = showAxes
        let borderColor = theme.border
        let flowColor = theme.flow
        let pressureColor = theme.pressure

        Canvas { context, size in
            let inset: CGFloat = drawAxes ? 8 : 3
            let plotRect = CGRect(
                x: inset,
                y: inset,
                width: max(size.width - inset * 2, 1),
                height: max(size.height - inset * 2, 1)
            )

            if drawAxes {
                for step in 0...2 {
                    let y = plotRect.minY + plotRect.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plotRect.minX, y: y))
                    grid.addLine(to: CGPoint(x: plotRect.maxX, y: y))
                    context.stroke(grid, with: .color(borderColor), lineWidth: 0.75)
                }
            }

            guard !planned.isEmpty else { return }
            let grouped = Dictionary(grouping: planned, by: \.stageIndex)
            for stageIndex in grouped.keys.sorted() {
                guard let segment = grouped[stageIndex], segment.count >= 2 else { continue }
                var path = Path()
                for (offset, pt) in segment.enumerated() {
                    let px = plotRect.minX + CGFloat(pt.x) * plotRect.width
                    let py = plotRect.maxY - CGFloat(pt.y) * plotRect.height
                    if offset == 0 {
                        path.move(to: CGPoint(x: px, y: py))
                    } else {
                        path.addLine(to: CGPoint(x: px, y: py))
                    }
                }
                let strokeColor = segment.first?.isFlow == true ? flowColor : pressureColor
                context.stroke(
                    path,
                    with: .color(strokeColor),
                    style: StrokeStyle(lineWidth: drawAxes ? 3 : 2, lineCap: .round, lineJoin: .round)
                )
            }
        }
    }
}
