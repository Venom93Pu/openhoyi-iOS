import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Live SwiftUI `Canvas` sparkline for any `CustomCurveDocument` (schema 1/2/3).
/// Always uses locked semantic pressure/flow colors and supports solid backing over photo wallpapers.
struct CustomCurveSparklineView: View {
    let document: CustomCurveDocument
    var showAxes: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let doc = document
        let drawAxes = showAxes
        let borderColor = theme.border
        let pressureColor = theme.pressure
        let flowColor = theme.flow

        Canvas { context, size in
            let inset: CGFloat = drawAxes ? 8 : 3
            let plot = CGRect(
                x: inset,
                y: inset,
                width: max(size.width - inset * 2, 1),
                height: max(size.height - inset * 2, 1)
            )

            if drawAxes {
                for step in 0...2 {
                    let y = plot.minY + plot.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    context.stroke(grid, with: .color(borderColor), lineWidth: 0.75)
                }
            }

            let stages = doc.stages
            guard !stages.isEmpty else { return }

            let weights: [Double] = stages.enumerated().map { idx, stage in
                let waterMl = Double(stage.waterTenthsMl) / 10.0
                if waterMl > 0 { return waterMl }
                if idx == 0, let dur = doc.configuration?.firstDurationSeconds, dur > 0 {
                    return Double(dur)
                }
                return 10.0
            }
            let totalWeight = max(weights.reduce(0, +), 1.0)
            var cursor = 0.0
            var previousEnd: CGPoint?

            for (idx, stage) in stages.enumerated() {
                let isFlow = doc.controlMode == .flowRaw || doc.isFlowStage(index: idx)
                let maxScale: Double = isFlow ? 100.0 : 120.0
                let normalizedY = min(max(Double(stage.target) / maxScale, 0.0), 1.0)
                let x0 = plot.minX + CGFloat(cursor / totalWeight) * plot.width
                cursor += weights[idx]
                let x1 = plot.minX + CGFloat(cursor / totalWeight) * plot.width
                let py = plot.maxY - CGFloat(normalizedY) * plot.height

                let startPoint = CGPoint(x: x0, y: py)
                let endPoint = CGPoint(x: x1, y: py)

                if let prev = previousEnd {
                    var connector = Path()
                    connector.move(to: prev)
                    connector.addLine(to: startPoint)
                    context.stroke(
                        connector,
                        with: .color(borderColor),
                        style: StrokeStyle(lineWidth: drawAxes ? 1.5 : 1, dash: [3, 3])
                    )
                }

                var seg = Path()
                seg.move(to: startPoint)
                seg.addLine(to: endPoint)
                context.stroke(
                    seg,
                    with: .color(isFlow ? flowColor : pressureColor),
                    style: StrokeStyle(lineWidth: drawAxes ? 3 : 2, lineCap: .round, lineJoin: .round)
                )
                previousEnd = endPoint
            }
        }
    }
}

/// Editor sheet supporting Pressure (schema 1/2), Pressure Advanced (schema 3),
/// and Flow (schema 3, 2..4 stages) custom curves with live sparkline preview
/// and real-time `CustomCurveStartPolicy` / `CustomPressureStartPolicy` validation.
struct CustomCurveEditorView: View {
    private enum EditorMode: String, CaseIterable, Identifiable {
        case pressureLegacy
        case pressureAdvanced
        case flow

        var id: String { rawValue }
    }

    private struct EditableStage: Identifiable, Equatable {
        let id: UUID
        var target: Int
        var waterMl: Int

        init(id: UUID = UUID(), target: Int, waterMl: Int) {
            self.id = id
            self.target = target
            self.waterMl = waterMl
        }
    }

    @Bindable var store: AppShellStore
    let original: CustomCurveDocument?
    var isEmbeddedStepEditor: Bool = false
    var onSaved: ((CustomCurveDocument) -> Void)?
    var onDeleted: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var curveId: String
    @State private var name: String
    @State private var category: String
    @State private var mode: EditorMode
    @State private var isReadOnlyFlowRaw: Bool
    @State private var temperatureC: Int
    @State private var targetWeightTenthsG: Int
    @State private var useExplicitWaterLimit: Bool
    @State private var totalWaterLimitMl: Int
    @State private var pressureLogic: Bool
    @State private var firstSegmentFlowMode: Bool
    @State private var preinfusionSeconds: Int
    @State private var firstDurationSeconds: Int
    @State private var compensationTenthsG: Int
    @State private var stages: [EditableStage]

    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var confirmDelete: Bool = false

    private let categoryOptions: [String] = ["", "深烘", "中烘", "浅烘", "超萃"]

    init(
        store: AppShellStore,
        original: CustomCurveDocument?,
        prefill: CustomCurveDocument? = nil,
        isEmbeddedStepEditor: Bool = false,
        onSaved: ((CustomCurveDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.isEmbeddedStepEditor = isEmbeddedStepEditor
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        let seed = original ?? prefill ?? Self.defaultFlowCurve()
        _curveId = State(initialValue: original?.id ?? CustomCurveDocument.newId())
        _name = State(initialValue: seed.name)
        _category = State(initialValue: seed.category ?? "")
        _isReadOnlyFlowRaw = State(initialValue: seed.controlMode == .flowRaw)

        let initialMode: EditorMode
        if seed.controlMode == .flow {
            initialMode = .flow
        } else if seed.configuration != nil {
            initialMode = .pressureAdvanced
        } else {
            initialMode = .pressureLegacy
        }
        _mode = State(initialValue: initialMode)
        _temperatureC = State(initialValue: min(max(seed.temperatureC, 75), 105))
        _targetWeightTenthsG = State(initialValue: min(max(seed.targetHundredthsGram / 10, 0), 2000))
        _useExplicitWaterLimit = State(initialValue: seed.totalWaterLimitMl != nil)
        let assignedMl = max(1, seed.stages.reduce(0) { $0 + ($1.waterTenthsMl / 10) })
        _totalWaterLimitMl = State(initialValue: seed.totalWaterLimitMl ?? assignedMl)
        _pressureLogic = State(initialValue: seed.configuration?.pressureLogic ?? false)
        _firstSegmentFlowMode = State(initialValue: seed.configuration?.firstSegmentFlowMode ?? (initialMode == .flow))
        _preinfusionSeconds = State(initialValue: seed.configuration?.preinfusionSeconds ?? 0)
        _firstDurationSeconds = State(initialValue: seed.configuration?.firstDurationSeconds ?? 0)
        _compensationTenthsG = State(initialValue: (seed.configuration?.compensationHundredthsGram ?? 0) / 10)
        _stages = State(initialValue: seed.stages.map {
            EditableStage(target: $0.target, waterMl: $0.waterTenthsMl / 10)
        })
    }

    static func defaultFlowCurve() -> CustomCurveDocument {
        CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: "Custom Flow",
            temperatureC: 93,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [
                .init(target: 35, waterTenthsMl: 300),
                .init(target: 40, waterTenthsMl: 600),
            ],
            totalWaterLimitMl: 90,
            configuration: .init(
                pressureLogic: false,
                variableFlowLogic: true,
                firstSegmentFlowMode: true,
                preinfusionSeconds: 0,
                firstDurationSeconds: 0,
                compensationHundredthsGram: 0,
                inactiveStages: [
                    .init(target: 0, waterTenthsMl: 0),
                    .init(target: 0, waterTenthsMl: 0),
                ]
            )
        )
    }

    private var isPhotoWallpaper: Bool {
        if case .photo = store.pageBackgroundConfig.choice { return true }
        return false
    }

    private var assignedWaterMl: Int {
        stages.reduce(0) { $0 + $1.waterMl }
    }

    private var maxSupportedWaterLimitMl: Int {
        max(assignedWaterMl, 800)
    }

    private var candidateDocument: CustomCurveDocument {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? " " : trimmedName
        let resolvedCategory: String? = category.isEmpty ? nil : category
        let stageModels = stages.map {
            CustomCurveDocument.Stage(target: $0.target, waterTenthsMl: $0.waterMl * 10)
        }
        let targetHundredths = targetWeightTenthsG * 10

        if isReadOnlyFlowRaw, let original {
            return original
        }

        switch mode {
        case .pressureLegacy:
            return CustomCurveDocument(
                id: curveId,
                name: resolvedName,
                temperatureC: temperatureC,
                targetHundredthsGram: targetHundredths,
                controlMode: .pressure,
                stages: stageModels,
                totalWaterLimitMl: useExplicitWaterLimit ? totalWaterLimitMl : nil,
                configuration: nil,
                category: resolvedCategory
            )
        case .pressureAdvanced:
            let inactive = Array(
                repeating: CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                count: max(0, 4 - stageModels.count)
            )
            return CustomCurveDocument(
                id: curveId,
                name: resolvedName,
                temperatureC: temperatureC,
                targetHundredthsGram: targetHundredths,
                controlMode: .pressure,
                stages: stageModels,
                totalWaterLimitMl: useExplicitWaterLimit ? totalWaterLimitMl : nil,
                configuration: .init(
                    pressureLogic: pressureLogic,
                    variableFlowLogic: false,
                    firstSegmentFlowMode: false,
                    preinfusionSeconds: preinfusionSeconds,
                    firstDurationSeconds: firstDurationSeconds,
                    compensationHundredthsGram: compensationTenthsG * 10,
                    inactiveStages: inactive
                ),
                category: resolvedCategory
            )
        case .flow:
            let inactive = Array(
                repeating: CustomCurveDocument.Stage(target: 0, waterTenthsMl: 0),
                count: max(0, 4 - stageModels.count)
            )
            return CustomCurveDocument(
                id: curveId,
                name: resolvedName,
                temperatureC: temperatureC,
                targetHundredthsGram: targetHundredths,
                controlMode: .flow,
                stages: stageModels,
                totalWaterLimitMl: useExplicitWaterLimit ? totalWaterLimitMl : nil,
                configuration: .init(
                    pressureLogic: pressureLogic,
                    variableFlowLogic: true,
                    firstSegmentFlowMode: firstSegmentFlowMode,
                    preinfusionSeconds: preinfusionSeconds,
                    firstDurationSeconds: firstDurationSeconds,
                    compensationHundredthsGram: compensationTenthsG * 10,
                    inactiveStages: inactive
                ),
                category: resolvedCategory
            )
        }
    }

    private var validationIssues: [String] {
        if isReadOnlyFlowRaw { return [] }
        var issues: [String] = []
        let doc = candidateDocument
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(strings.bi("请输入曲线名称", "Curve name is required"))
        }
        do {
            try doc.validate()
        } catch {
            issues.append(error.localizedDescription)
        }

        if doc.configuration != nil {
            if doc.targetHundredthsGram > 0,
               let c = doc.configuration,
               c.compensationHundredthsGram >= doc.targetHundredthsGram {
                issues.append(strings.bi(
                    "停秤补偿必须小于目标重量",
                    "Scale compensation must be less than target weight"
                ))
            }
            if let profile = CustomCurveAdapter.profile(doc, scaleConnected: false, slot: 7) {
                if !CustomCurveStartPolicy.permits(profile.parameters) {
                    if mode == .flow {
                        issues.append(strings.bi(
                            "参数不符合 CustomCurveStartPolicy 槽位 7 限制（2–4 段、流速 1.0–10.0 ml/s、首段压力 0.5–10.0 bar、每段水量 ≤ 999 ml）",
                            "Parameters violate CustomCurveStartPolicy slot-7 limits (2–4 stages, flow 1.0–10.0 ml/s, stage-1 pressure 0.5–10.0 bar, water <= 999 ml)"
                        ))
                    } else {
                        issues.append(strings.bi(
                            "参数不符合 CustomCurveStartPolicy 槽位 7 限制（2–4 段、首段压力 0.5–12.0 bar、后续段 1.0–12.0 bar、每段水量 1–999 ml）",
                            "Parameters violate CustomCurveStartPolicy slot-7 limits (2–4 stages, stage-1 0.5–12.0 bar, later stages 1.0–12.0 bar, water 1–999 ml)"
                        ))
                    }
                }
            } else {
                issues.append(
                    mode == .flow
                        ? strings.bi(
                            "当前流量参数未通过 Schema 3 校验，无法在槽位 7 启动（需 2–4 段、流速 1.0–10.0 ml/s、首段压力 0.5–10.0 bar、后续段水量 > 0 且 ≤ 999 ml）",
                            "Flow parameters fail schema-3 checks for slot 7 (2–4 stages, flow 1.0–10.0 ml/s, stage-1 pressure 0.5–10.0 bar, later stages 1–999 ml)"
                        )
                        : strings.bi(
                            "当前压力进阶参数未通过 Schema 3 校验，无法在槽位 7 启动（需 2–4 段、首段 0.5–12.0 bar、后续段 1.0–12.0 bar、每段水量 1–999 ml）",
                            "Advanced pressure parameters fail schema-3 checks for slot 7 (2–4 stages, stage-1 0.5–12.0 bar, later stages 1.0–12.0 bar, water 1–999 ml)"
                        )
                )
            }
        } else {
            if let profile = CustomPressureCurveAdapter.profile(doc, scaleConnected: false, slot: 7) {
                if !CustomPressureStartPolicy.permits(profile.parameters) {
                    issues.append(strings.bi(
                        "压力参数不符合 CustomPressureStartPolicy 限制",
                        "Pressure parameters violate CustomPressureStartPolicy limits"
                    ))
                }
            } else {
                issues.append(strings.bi(
                    "压力曲线参数校验失败",
                    "Pressure curve adapter check failed"
                ))
            }
        }
        return Array(Set(issues)).sorted()
    }

    private func isFlowStage(_ index: Int) -> Bool {
        mode == .flow && (index > 0 || firstSegmentFlowMode)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isReadOnlyFlowRaw {
                        readOnlyNoticeCard
                    }

                    previewCard

                    if !isReadOnlyFlowRaw {
                        if !validationIssues.isEmpty {
                            validationBanner(issues: validationIssues)
                        }
                        if let errorMessage {
                            inlineErrorBanner(errorMessage)
                        }
                        basicsCard
                        modeCard
                        stagesCard
                        advancedCard
                        actionBar
                    }
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(
                original == nil
                    ? strings.bi("新建自定义曲线", "New Custom Curve")
                    : (isReadOnlyFlowRaw ? strings.bi("只读原始流量曲线", "Read-Only Flow Curve") : strings.bi("编辑自定义曲线", "Edit Custom Curve"))
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
            }
            .confirmationDialog(
                strings.bi("确认归档此自定义曲线？", "Archive this custom curve?"),
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(strings.bi("删除（6秒内可撤销）", "Delete (6s Undo)"), role: .destructive) {
                    Task { await deleteCurve() }
                }
                Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            }
        }
    }

    private var readOnlyNoticeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(theme.preheatAmber)
            Text(strings.bi(
                "此曲线为原始流量格式（flow-raw），仅支持只读预览与分享，不能直接修改保存。",
                "This curve uses read-only raw flow format (flow-raw). Preview and share are available, but direct editing is disabled."
            ))
            .hoyiTypography(.auxiliary)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1))
    }

    private var previewCard: some View {
        let doc = candidateDocument
        return cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(strings.bi("曲线实时预览", "Live Profile Preview"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text(validationIssues.isEmpty ? strings.bi("校验通过", "Valid") : strings.bi("待修正", "Needs Fix"))
                        .hoyiTypography(.navBottomLabel, weightOverride: 700)
                        .foregroundStyle(validationIssues.isEmpty ? theme.success : theme.alarm)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(theme.page))
                        .overlay(Capsule().stroke(validationIssues.isEmpty ? theme.success : theme.alarm, lineWidth: 1))
                }

                CustomCurveSparklineView(document: doc, showAxes: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 150)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                HStack(spacing: 12) {
                    legendChip(label: strings.bi("压力 (bar)", "Pressure (bar)"), color: theme.pressure)
                    legendChip(label: strings.bi("流速 (ml/s)", "Flow (ml/s)"), color: theme.flow)
                    Spacer()
                    Text("\(temperatureC)°C · \(assignedWaterMl) ml")
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }
            }
        }
    }

    private func validationBanner(issues: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.alarm)
                Text(strings.bi("参数校验未通过", "Validation Issues"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
            }
            ForEach(issues, id: \.self) { issue in
                Text("• \(issue)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.alarm, lineWidth: 1.5))
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .foregroundStyle(theme.alarm)
            Text(message)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.alarm, lineWidth: 1.5))
    }

    private var basicsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("基础参数", "Basics"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                TextField(strings.bi("曲线名称", "Curve Name"), text: $name)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                if !isEmbeddedStepEditor {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categoryOptions, id: \.self) { cat in
                                let selected = category == cat
                                let label = cat.isEmpty ? strings.bi("无分类", "None") : cat
                                Button {
                                    category = cat
                                } label: {
                                    Text(label)
                                        .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                        .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                                        .padding(.horizontal, 12)
                                        .hoyiTouchTarget()
                                        .background(Capsule().fill(selected ? theme.primary : theme.page))
                                        .overlay(Capsule().stroke(selected ? theme.primary : theme.border, lineWidth: 1))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                stepperRow(
                    title: strings.bi("冲煮温度", "Temperature"),
                    valueText: "\(temperatureC) °C",
                    value: $temperatureC,
                    range: CustomCurveDocument.temperatureRange,
                    step: 1,
                    accent: theme.temperature
                )

                stepperRow(
                    title: strings.bi("目标液重（0 为关闭）", "Target Weight (0 = off)"),
                    valueText: targetWeightTenthsG == 0 ? "—" : String(format: "%.1f g", Double(targetWeightTenthsG) / 10.0),
                    value: $targetWeightTenthsG,
                    range: 0...2000,
                    step: 5,
                    accent: theme.weight
                )
            }
        }
    }

    private var modeCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                Text(strings.bi("协议模式", "Control Schema"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                Picker(strings.bi("模式", "Mode"), selection: $mode) {
                    Text(strings.bi("压力 (v1/v2)", "Pressure (v1/v2)")).tag(EditorMode.pressureLegacy)
                    Text(strings.bi("压力进阶 (v3)", "Pressure (v3)")).tag(EditorMode.pressureAdvanced)
                    Text(strings.bi("流量 (v3)", "Flow (v3)")).tag(EditorMode.flow)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 48)
                .onChange(of: mode) { _, next in
                    applyModeChange(next)
                }

                Text(
                    mode == .flow
                        ? strings.bi("Schema 3 流量模式需 2–4 段，固定使用槽位 7 启动。", "Schema-3 flow curves require 2–4 stages and run on slot 7.")
                        : (mode == .pressureAdvanced
                            ? strings.bi("Schema 3 压力进阶需 2–4 段（首段 0.5–12.0 bar，后续段 1.0–12.0 bar，每段 1–999 ml），支持预浸泡、首段时长与停秤补偿，固定槽位 7。", "Schema-3 pressure requires 2–4 stages (stage 1: 0.5–12.0 bar, later: 1.0–12.0 bar, 1–999 ml each) on slot 7.")
                            : strings.bi("Schema 1/2 纯压力曲线支持 1–4 段，兼容槽位 1–5 与 7。", "Schema-1/2 pressure curves support 1–4 stages on slots 1–5 & 7."))
                )
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
            }
        }
    }

    private var stagesCard: some View {
        let minStages = (mode == .pressureLegacy) ? 1 : 2
        return cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(strings.bi("分段参数 (\(stages.count)/4)", "Stages (\(stages.count)/4)"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    if stages.count < 4 {
                        Button {
                            let flowNext = mode == .flow
                            stages.append(EditableStage(target: flowNext ? 35 : 60, waterMl: 30))
                        } label: {
                            Label(strings.bi("添加段", "Add Stage"), systemImage: "plus")
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                                .foregroundStyle(theme.onPrimary)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget()
                                .background(Capsule().fill(theme.primary))
                        }
                        .buttonStyle(.plain)
                    }
                }

                ForEach($stages) { $stage in
                    let stageId = stage.id
                    let index = stages.firstIndex(where: { $0.id == stageId }) ?? 0
                    let isFlow = isFlowStage(index)
                    let targetRange: ClosedRange<Int> = {
                        if isFlow { return 10...100 }
                        if mode == .flow { return 5...100 }
                        if mode == .pressureAdvanced { return index == 0 ? 5...120 : 10...120 }
                        return 0...120
                    }()
                    let unit = isFlow ? "ml/s" : "bar"
                    let stageColor = theme.stageColors[index % theme.stageColors.count]
                    let waterMin = (mode == .flow) ? 0 : 1
                    let waterMax = (mode == .pressureLegacy) ? 2000 : 999

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Circle().fill(stageColor).frame(width: 10, height: 10)
                            Text(strings.bi("阶段 \(index + 1) · \(isFlow ? "流速" : "压力")", "Stage \(index + 1) · \(isFlow ? "Flow" : "Pressure")"))
                                .hoyiTypography(.auxiliary, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                            Spacer()
                            if stages.count > minStages {
                                Button {
                                    guard let idx = stages.firstIndex(where: { $0.id == stageId }), stages.count > minStages else { return }
                                    stages.remove(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(theme.alarm)
                                        .hoyiTouchTarget()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(strings.bi("删除阶段 \(index + 1)", "Remove Stage \(index + 1)"))
                            }
                        }

                        stepperRow(
                            title: isFlow ? strings.bi("目标流速", "Target Flow") : strings.bi("目标压力", "Target Pressure"),
                            valueText: String(format: "%.1f %@", Double(stage.target) / 10.0, unit),
                            value: $stage.target,
                            range: targetRange,
                            step: 1,
                            accent: isFlow ? theme.flow : theme.pressure
                        )

                        stepperRow(
                            title: strings.bi("阶段水量", "Stage Water"),
                            valueText: "\(stage.waterMl) ml",
                            value: $stage.waterMl,
                            range: waterMin...waterMax,
                            step: 5,
                            accent: theme.water
                        )
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
            }
        }
    }

    private var advancedCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("水量上限与高级选项", "Water Limit & Advanced"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                Toggle(isOn: $useExplicitWaterLimit) {
                    Text(strings.bi("指定总水量上限", "Override Total Water Limit"))
                        .hoyiTypography(.body)
                        .foregroundStyle(theme.ink)
                }
                .frame(minHeight: 48)
                .tint(theme.primary)

                if useExplicitWaterLimit {
                    stepperRow(
                        title: strings.bi("总水量上限", "Max Water"),
                        valueText: "\(totalWaterLimitMl) ml",
                        value: $totalWaterLimitMl,
                        range: 1...maxSupportedWaterLimitMl,
                        step: 5,
                        accent: theme.water
                    )
                }

                if mode != .pressureLegacy {
                    if mode == .flow {
                        Toggle(isOn: $firstSegmentFlowMode) {
                            Text(strings.bi("首段使用流速控制", "Stage 1 Flow Control"))
                                .hoyiTypography(.body)
                                .foregroundStyle(theme.ink)
                        }
                        .frame(minHeight: 48)
                        .tint(theme.primary)
                        .onChange(of: firstSegmentFlowMode) { _, isFlow in
                            guard !stages.isEmpty else { return }
                            if isFlow {
                                stages[0].target = min(max(stages[0].target, 10), 100)
                            } else {
                                stages[0].target = min(max(stages[0].target, 5), 100)
                            }
                        }
                    }

                    Toggle(isOn: $pressureLogic) {
                        Text(strings.bi("压力逻辑标志 (pressureLogic)", "Pressure Logic Flag"))
                            .hoyiTypography(.body)
                            .foregroundStyle(theme.ink)
                    }
                    .frame(minHeight: 48)
                    .tint(theme.primary)

                    stepperRow(
                        title: strings.bi("预浸泡时长", "Preinfusion"),
                        valueText: "\(preinfusionSeconds) s",
                        value: $preinfusionSeconds,
                        range: 0...127,
                        step: 1,
                        accent: theme.flow
                    )

                    stepperRow(
                        title: strings.bi("首段时长上限", "Stage 1 Duration"),
                        valueText: "\(firstDurationSeconds) s",
                        value: $firstDurationSeconds,
                        range: 0...254,
                        step: 1,
                        accent: theme.flow
                    )

                    stepperRow(
                        title: strings.bi("停秤补偿", "Scale Compensation"),
                        valueText: String(format: "%.1f g", Double(compensationTenthsG) / 10.0),
                        value: $compensationTenthsG,
                        range: -1000...1000,
                        step: 1,
                        accent: theme.weight
                    )
                }
            }
        }
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            Button {
                Task { await saveCurve() }
            } label: {
                HStack(spacing: 8) {
                    if isSaving {
                        ProgressView().tint(theme.onPrimary)
                    }
                    Text(isEmbeddedStepEditor
                        ? strings.bi("应用到步骤", "Apply to Step")
                        : strings.bi("保存曲线", "Save Curve"))
                        .hoyiTypography(.action, weightOverride: 700)
                }
                .foregroundStyle(validationIssues.isEmpty && !isSaving ? theme.onPrimary : theme.onDisabled)
                .frame(maxWidth: .infinity)
                .hoyiPrimaryTouchTarget()
                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(validationIssues.isEmpty && !isSaving ? theme.primary : theme.disabled))
            }
            .buttonStyle(.plain)
            .disabled(!validationIssues.isEmpty || isSaving)
            .accessibilityIdentifier("custom_curve_save_button")

            if !isEmbeddedStepEditor, original != nil {
                HStack(spacing: 10) {
                    Button {
                        Task { await saveCopy() }
                    } label: {
                        Text(strings.bi("另存为副本", "Save Copy"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(!validationIssues.isEmpty || isSaving)

                    Button {
                        confirmDelete = true
                    } label: {
                        Text(strings.bi("删除", "Delete"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.alarm)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.alarm, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(isSaving)
                }
            }
        }
    }

    private func stepperRow(
        title: String,
        valueText: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        step: Int,
        accent: Color
    ) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                Text(valueText)
                    .hoyiTypography(.compactMetric, weightOverride: 700)
                    .foregroundStyle(accent)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            Button {
                value.wrappedValue = max(range.lowerBound, value.wrappedValue - step)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .hoyiTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(value.wrappedValue <= range.lowerBound)

            Button {
                value.wrappedValue = min(range.upperBound, value.wrappedValue + step)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.ink)
                    .hoyiTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(value.wrappedValue >= range.upperBound)
        }
    }

    private func legendChip(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .hoyiTypography(.navBottomLabel, weightOverride: 500)
                .foregroundStyle(theme.ink)
        }
    }

    private func cardContainer<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: theme.cardRadius)
                    .fill(isPhotoWallpaper ? theme.surface.opacity(0.98) : theme.surface)
            )
            .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.border, lineWidth: 1))
    }

    private func applyModeChange(_ next: EditorMode) {
        if next == .flow {
            if stages.count < 2 {
                stages.append(EditableStage(target: 40, waterMl: 45))
            }
            firstSegmentFlowMode = true
            for idx in stages.indices {
                stages[idx].target = min(max(stages[idx].target, 10), 100)
                stages[idx].waterMl = min(max(stages[idx].waterMl, idx == 0 ? 0 : 10), 999)
            }
            if stages[0].waterMl == 0 && firstDurationSeconds == 0 {
                stages[0].waterMl = 30
            }
            firstDurationSeconds = min(firstDurationSeconds, 254)
        } else if next == .pressureAdvanced {
            firstSegmentFlowMode = false
            if stages.count < 2 {
                stages.append(EditableStage(target: 60, waterMl: 30))
            }
            for idx in stages.indices {
                let minTarget = idx == 0 ? 5 : 10
                stages[idx].target = min(max(stages[idx].target, minTarget), 120)
                stages[idx].waterMl = min(max(stages[idx].waterMl, 1), 999)
            }
            firstDurationSeconds = min(firstDurationSeconds, 254)
        } else {
            firstSegmentFlowMode = false
            for idx in stages.indices {
                stages[idx].waterMl = max(stages[idx].waterMl, 1)
                stages[idx].target = min(max(stages[idx].target, 0), 120)
            }
        }
    }

    private func saveCurve() async {
        errorMessage = nil
        let doc = candidateDocument
        if isEmbeddedStepEditor {
            onSaved?(doc)
            dismiss()
            return
        }
        isSaving = true
        defer { isSaving = false }
        do {
            try await store.saveCustomCurve(doc, expected: original)
            onSaved?(doc)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func saveCopy() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let copied = try await store.saveCustomCurveCopy(candidateDocument)
            onSaved?(copied)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteCurve() async {
        guard let original else { return }
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await store.deleteCustomCurve(id: original.id, expected: original)
            onDeleted?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
