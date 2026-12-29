import HoyiData
import HoyiPresentation
import HoyiProtocol
import HoyiSession
import SwiftUI

/// Horizontal timeline `Canvas` preview for multi-stage pour-over sequences (`AUTO_POUR` & `CUSTOM_GROUP`).
/// Highlights pour phases using locked semantic colors and rest gaps with subtle dashed tracks.
struct SequenceTimelinePreviewView: View {
    let document: CurveSequenceDocument
    var showAxes: Bool = false

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let runs = document.buildRuns()
        let drawAxes = showAxes
        let borderColor = theme.border
        let mutedColor = theme.muted
        let flowColor = theme.flow
        let pressureColor = theme.pressure
        let stageColors = theme.stageColors

        Canvas { context, size in
            let inset: CGFloat = drawAxes ? 8 : 3
            let plot = CGRect(
                x: inset,
                y: inset,
                width: max(size.width - inset * 2, 1),
                height: max(size.height - inset * 2, 1)
            )

            if drawAxes {
                var base = Path()
                base.move(to: CGPoint(x: plot.minX, y: plot.maxY))
                base.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                context.stroke(base, with: .color(borderColor), lineWidth: 1)
            }

            guard !runs.isEmpty else { return }
            let totalSeconds = max(
                Double(runs.reduce(0) { $0 + max($1.estimatedPourSeconds, 1) + max($1.minRestAfterSeconds, 0) }),
                1.0
            )
            let maxWater = max(Double(runs.map(\.plannedWaterMl).max() ?? 1), 1.0)
            var cursor = 0.0

            for (index, run) in runs.enumerated() {
                let pourSec = Double(max(run.estimatedPourSeconds, 1))
                let restSec = Double(max(run.minRestAfterSeconds, 0))
                let x0 = plot.minX + CGFloat(cursor / totalSeconds) * plot.width
                let w = max(CGFloat(pourSec / totalSeconds) * plot.width, 3)
                let heightRatio = min(max(Double(run.plannedWaterMl) / maxWater, 0.25), 1.0)
                let barH = plot.height * CGFloat(heightRatio) * (drawAxes ? 0.88 : 0.92)
                let rect = CGRect(x: x0, y: plot.maxY - barH, width: w, height: barH)

                let color: Color
                if run.maxPressureTenthsBar > 0 {
                    color = pressureColor
                } else if drawAxes {
                    color = stageColors[index % stageColors.count]
                } else {
                    color = flowColor
                }
                context.fill(Path(roundedRect: rect, cornerRadius: drawAxes ? 4 : 2), with: .color(color))

                cursor += pourSec
                if restSec > 0 {
                    let rx0 = plot.minX + CGFloat(cursor / totalSeconds) * plot.width
                    let rx1 = plot.minX + CGFloat((cursor + restSec) / totalSeconds) * plot.width
                    let ry = plot.maxY - 2
                    var restLine = Path()
                    restLine.move(to: CGPoint(x: rx0, y: ry))
                    restLine.addLine(to: CGPoint(x: rx1, y: ry))
                    context.stroke(
                        restLine,
                        with: .color(mutedColor.opacity(0.6)),
                        style: StrokeStyle(lineWidth: 2, dash: [2, 2])
                    )
                    cursor += restSec
                }
            }
        }
    }
}

/// Checks whether any stage in a sequence exceeds 2.0 bar (`> 20` tenths bar) of non-flow pressure,
/// indicating a channeling risk on pour-over beds.
enum SequenceSafetyInspector {
    static let channelingPressureThresholdTenthsBar = 20

    static func maxPressureTenthsBar(in document: CurveSequenceDocument) -> Int {
        let fromRuns = document.buildRuns().map(\.maxPressureTenthsBar).max() ?? 0
        guard let steps = document.customGroup?.steps else { return fromRuns }
        let fromSteps = steps.flatMap { step in
            step.curve.stages.enumerated().compactMap { idx, stage -> Int? in
                step.curve.isFlowStage(index: idx) ? nil : stage.target
            }
        }.max() ?? 0
        return max(fromRuns, fromSteps)
    }

    static func hasHighPressureChannelingRisk(_ document: CurveSequenceDocument) -> Bool {
        maxPressureTenthsBar(in: document) > channelingPressureThresholdTenthsBar
    }
}

/// Multi-stage sequence editor supporting `AUTO_POUR` and `CUSTOM_GROUP`,
/// rest durations (`4...180s`), persistent high-pressure (`> 2.0 bar`) channeling warning banner,
/// read-only preset duplication, and save/copy/delete (with 6s undo).
struct CurveSequenceEditorView: View {
    private struct EditableStep: Identifiable, Equatable {
        let id: UUID
        var sourceCurveId: String?
        var stepName: String
        var curve: CustomCurveDocument
        var repeatCount: Int
        var restAfterSeconds: Int

        init(
            id: UUID = UUID(),
            sourceCurveId: String? = nil,
            stepName: String,
            curve: CustomCurveDocument,
            repeatCount: Int = 1,
            restAfterSeconds: Int = 15
        ) {
            self.id = id
            self.sourceCurveId = sourceCurveId
            self.stepName = stepName
            self.curve = curve
            self.repeatCount = repeatCount
            self.restAfterSeconds = restAfterSeconds
        }
    }

    @Bindable var store: AppShellStore
    let original: CurveSequenceDocument?
    var onSaved: ((CurveSequenceDocument) -> Void)?
    var onDeleted: (() -> Void)?
    var onShare: ((CurveSequenceDocument) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var sequenceId: String
    @State private var isReadOnlyPreset: Bool
    @State private var name: String
    @State private var mode: CurveSequenceDocument.Mode
    @State private var targetWeightTenthsG: Int
    @State private var hasOptionalDose: Bool
    @State private var doseTenthsG: Int
    @State private var brewNote: String

    // AUTO_POUR fields
    @State private var pours: Int
    @State private var waterPerPourMl: Int
    @State private var useFirstPourMl: Bool
    @State private var firstPourMl: Int
    @State private var flowTenthsMlPerSec: Int
    @State private var cycleEverySeconds: Int
    @State private var useFirstCycleSeconds: Bool
    @State private var firstCycleSeconds: Int
    @State private var startTempC: Int
    @State private var useLaterTempC: Bool
    @State private var laterTempC: Int
    @State private var changeAtPour: Int

    // CUSTOM_GROUP fields
    @State private var groupRepeatCount: Int
    @State private var steps: [EditableStep]
    @State private var editingStepId: UUID?
    @State private var showCloneFromCurveSheet: Bool = false

    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var confirmDelete: Bool = false

    init(
        store: AppShellStore,
        original: CurveSequenceDocument?,
        onSaved: ((CurveSequenceDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil,
        onShare: ((CurveSequenceDocument) -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        self.onShare = onShare

        let seed = original ?? Self.defaultAutoPourSequence()
        _sequenceId = State(initialValue: seed.id)
        _isReadOnlyPreset = State(initialValue: seed.isPreset)
        _name = State(initialValue: seed.name)
        _mode = State(initialValue: seed.mode)
        _targetWeightTenthsG = State(initialValue: seed.targetHundredthsGram / 10)
        _hasOptionalDose = State(initialValue: seed.doseTenthsGram != nil)
        _doseTenthsG = State(initialValue: seed.autoPour?.doseTenthsGram ?? seed.doseTenthsGram ?? 150)
        _brewNote = State(initialValue: seed.brewNote ?? "")

        let ap = seed.autoPour ?? CurveSequenceDocument.AutoPourConfig()
        _pours = State(initialValue: ap.pours)
        _waterPerPourMl = State(initialValue: ap.waterPerPourMl)
        _useFirstPourMl = State(initialValue: ap.firstPourMl != nil)
        _firstPourMl = State(initialValue: ap.firstPourMl ?? ap.waterPerPourMl)
        _flowTenthsMlPerSec = State(initialValue: ap.flowTenthsMlPerSecond)
        _cycleEverySeconds = State(initialValue: ap.cycleEverySeconds)
        _useFirstCycleSeconds = State(initialValue: ap.firstCycleSeconds != nil)
        _firstCycleSeconds = State(initialValue: ap.firstCycleSeconds ?? ap.cycleEverySeconds)
        _startTempC = State(initialValue: ap.startTemperatureC)
        _useLaterTempC = State(initialValue: ap.laterTemperatureC != nil)
        _laterTempC = State(initialValue: ap.laterTemperatureC ?? ap.startTemperatureC)
        _changeAtPour = State(initialValue: min(max(ap.changeAtPour, 2), ap.pours))

        let cg = seed.customGroup ?? CurveSequenceDocument.CustomGroupConfig(steps: Self.defaultGroupSteps(), groupRepeatCount: 1)
        _groupRepeatCount = State(initialValue: cg.groupRepeatCount)
        _steps = State(initialValue: cg.steps.map {
            EditableStep(
                sourceCurveId: $0.sourceCurveId,
                stepName: $0.stepName,
                curve: $0.curve,
                repeatCount: $0.repeatCount,
                restAfterSeconds: $0.restAfterSeconds
            )
        })
    }

    private static func defaultAutoPourSequence() -> CurveSequenceDocument {
        CurveSequenceDocument(
            id: CurveSequenceDocument.newId(),
            name: "Custom Pour-Over",
            targetHundredthsGram: 0,
            mode: .autoPour,
            autoPour: .init()
        )
    }

    private static func defaultGroupSteps() -> [CurveSequenceDocument.GroupStep] {
        [
            .init(stepName: "Bloom (50 mL)", curve: makeStepFlowCurve(name: "Bloom", tempC: 93, flowTenths: 30, volumeMl: 50), repeatCount: 1, restAfterSeconds: 15),
            .init(stepName: "Pour 1 (70 mL)", curve: makeStepFlowCurve(name: "Pour 1", tempC: 93, flowTenths: 35, volumeMl: 70), repeatCount: 1, restAfterSeconds: 12),
        ]
    }

    private static func makeStepFlowCurve(name: String, tempC: Int, flowTenths: Int, volumeMl: Int) -> CustomCurveDocument {
        let firstHalf = max(1, volumeMl / 2)
        let secondHalf = max(1, volumeMl - firstHalf)
        return CustomCurveDocument(
            id: CustomCurveDocument.newId(),
            name: name,
            temperatureC: tempC,
            targetHundredthsGram: 0,
            controlMode: .flow,
            stages: [
                .init(target: flowTenths, waterTenthsMl: firstHalf * 10),
                .init(target: flowTenths, waterTenthsMl: secondHalf * 10),
            ],
            totalWaterLimitMl: volumeMl,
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

    private var candidateDocument: CurveSequenceDocument {
        if isReadOnlyPreset, let original {
            return original
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? " " : trimmedName
        let trimmedNote = brewNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNote: String? = trimmedNote.isEmpty ? nil : trimmedNote

        switch mode {
        case .autoPour:
            let safeChangeAt = min(max(changeAtPour, 2), max(pours, 2))
            return CurveSequenceDocument(
                id: sequenceId,
                name: resolvedName,
                targetHundredthsGram: targetWeightTenthsG * 10,
                mode: .autoPour,
                autoPour: .init(
                    pours: pours,
                    waterPerPourMl: waterPerPourMl,
                    firstPourMl: useFirstPourMl ? firstPourMl : nil,
                    flowTenthsMlPerSecond: flowTenthsMlPerSec,
                    cycleEverySeconds: cycleEverySeconds,
                    firstCycleSeconds: useFirstCycleSeconds ? firstCycleSeconds : nil,
                    startTemperatureC: startTempC,
                    laterTemperatureC: useLaterTempC ? laterTempC : nil,
                    changeAtPour: safeChangeAt,
                    doseTenthsGram: doseTenthsG
                ),
                doseTenthsGram: hasOptionalDose ? doseTenthsG : nil,
                brewNote: resolvedNote
            )
        case .customGroup:
            return CurveSequenceDocument(
                id: sequenceId,
                name: resolvedName,
                targetHundredthsGram: targetWeightTenthsG * 10,
                mode: .customGroup,
                customGroup: .init(
                    steps: steps.map {
                        .init(
                            sourceCurveId: $0.sourceCurveId,
                            stepName: $0.stepName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Step" : $0.stepName,
                            curve: $0.curve,
                            repeatCount: $0.repeatCount,
                            restAfterSeconds: $0.restAfterSeconds
                        )
                    },
                    groupRepeatCount: groupRepeatCount
                ),
                doseTenthsGram: hasOptionalDose ? doseTenthsG : nil,
                brewNote: resolvedNote
            )
        }
    }

    private var validationIssues: [String] {
        if isReadOnlyPreset { return [] }
        var issues: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(strings.bi("请输入序列名称", "Sequence name is required"))
        }
        let doc = candidateDocument
        do {
            try doc.validate()
        } catch {
            issues.append(error.localizedDescription)
        }
        if doc.mode == .customGroup {
            let totalRuns = steps.reduce(0) { $0 + $1.repeatCount } * groupRepeatCount
            if !(2...20).contains(totalRuns) {
                issues.append(strings.bi(
                    "总执行轮数需在 2–20 次之间（当前 \(totalRuns) 次）",
                    "Total expanded runs must be 2–20 (currently \(totalRuns))"
                ))
            }
        }
        return Array(Set(issues)).sorted()
    }

    var body: some View {
        let doc = candidateDocument
        let highPressureRisk = SequenceSafetyInspector.hasHighPressureChannelingRisk(doc)
        let maxPressureTenths = SequenceSafetyInspector.maxPressureTenthsBar(in: doc)
        let runs = doc.buildRuns()

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isReadOnlyPreset {
                        presetReadOnlyCard(doc)
                    }

                    // Persistent channeling warning banner (NEVER transient toast!)
                    if highPressureRisk {
                        highPressureWarningBanner(maxPressureTenths: maxPressureTenths)
                    }

                    timelineCard(doc: doc, runs: runs)

                    if !isReadOnlyPreset {
                        if !validationIssues.isEmpty {
                            validationBanner(validationIssues)
                        }
                        if let errorMessage {
                            inlineErrorBanner(errorMessage)
                        }
                        basicsCard
                        if mode == .autoPour {
                            autoPourCard
                        } else {
                            customGroupCard
                        }
                        noteCard
                    } else if let note = CurveSequenceCatalog.preparationNote(for: doc) ?? doc.brewNote {
                        cardContainer {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(strings.bi("冲煮说明", "Brewing Notes"))
                                    .hoyiTypography(.action, weightOverride: 700)
                                    .foregroundStyle(theme.ink)
                                Text(note)
                                    .hoyiTypography(.body)
                                    .foregroundStyle(theme.muted)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    runBreakdownCard(runs: runs)
                    actionBar(doc: doc)
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .background(theme.page)
            .navigationTitle(
                isReadOnlyPreset
                    ? strings.bi("预设序列详情", "Preset Sequence")
                    : (original == nil ? strings.bi("新建编排序列", "New Sequence") : strings.bi("编辑编排序列", "Edit Sequence"))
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
            .sheet(item: Binding(
                get: { editingStepId.flatMap { id in steps.first(where: { $0.id == id }) } },
                set: { if $0 == nil { editingStepId = nil } }
            )) { step in
                CustomCurveEditorView(
                    store: store,
                    original: nil,
                    prefill: step.curve,
                    isEmbeddedStepEditor: true,
                    onSaved: { updatedCurve in
                        if let idx = steps.firstIndex(where: { $0.id == step.id }) {
                            steps[idx].curve = updatedCurve
                        }
                    }
                )
            }
            .sheet(isPresented: $showCloneFromCurveSheet) {
                cloneCurvePickerSheet
            }
            .confirmationDialog(
                strings.bi("确认归档此编排序列？", "Archive this sequence?"),
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(strings.bi("删除（6秒内可撤销）", "Delete (6s Undo)"), role: .destructive) {
                    Task { await deleteSequence() }
                }
                Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            }
        }
    }

    private func presetReadOnlyCard(_ doc: CurveSequenceDocument) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(theme.primary)
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("内置只读预设 · \(doc.id)", "Built-in Read-Only Preset · \(doc.id)"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "预设序列不可直接修改。点击下方“复制为自定义序列”即可创建可编辑副本。",
                    "Preset sequences are read-only. Duplicate as a custom sequence to customize parameters."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.primary, lineWidth: 1))
    }

    private func highPressureWarningBanner(maxPressureTenths: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.alarm)
            VStack(alignment: .leading, spacing: 4) {
                Text(strings.bi("高压通道效应警告 (> 2.0 bar)", "High-Pressure Channeling Warning (> 2.0 bar)"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
                Text(strings.bi(
                    "检测到非流量段压力最高达 \(String(format: "%.1f", Double(maxPressureTenths) / 10.0)) bar，手冲粉床易发生通道效应与飞溅，请确认滤杯与研磨度。",
                    "Non-flow stage reaches \(String(format: "%.1f", Double(maxPressureTenths) / 10.0)) bar. Pour-over beds risk channeling or splashing above 2.0 bar — double-check grind and dripper."
                ))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.warningSurface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.warningBorder, lineWidth: 1.5))
        .accessibilityIdentifier("sequence_high_pressure_warning")
    }

    private func timelineCard(doc: CurveSequenceDocument, runs: [CurveSequenceDocument.PlannedRun]) -> some View {
        let totalWater = runs.reduce(0) { $0 + $1.plannedWaterMl }
        let totalSec = runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }

        return cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(strings.bi("序列时间线预览", "Sequence Timeline"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(runs.count) \(strings.bi("段", "runs")) · \(totalWater) ml · ~\(totalSec)s")
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.muted)
                        .monospacedDigit()
                }

                SequenceTimelinePreviewView(document: doc, showAxes: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
            }
        }
    }

    private var basicsCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings.bi("基础设置", "Basics"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                TextField(strings.bi("序列名称", "Sequence Name"), text: $name)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                Picker(strings.bi("编排模式", "Mode"), selection: $mode) {
                    Text("AUTO_POUR").tag(CurveSequenceDocument.Mode.autoPour)
                    Text("CUSTOM_GROUP").tag(CurveSequenceDocument.Mode.customGroup)
                }
                .pickerStyle(.segmented)
                .frame(minHeight: 48)

                stepperRow(
                    title: strings.bi("总目标液重（0 为关闭）", "Total Target Weight (0 = off)"),
                    valueText: targetWeightTenthsG == 0 ? "—" : String(format: "%.1f g", Double(targetWeightTenthsG) / 10.0),
                    value: $targetWeightTenthsG,
                    range: 0...6000,
                    step: 10,
                    accent: theme.weight
                )
            }
        }
    }

    private var autoPourCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                Text("AUTO_POUR")
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                stepperRow(title: strings.bi("注水段数", "Pours"), valueText: "\(pours)", value: $pours, range: 2...10, step: 1, accent: theme.flow)
                    .onChange(of: pours) { _, next in
                        if changeAtPour > next { changeAtPour = next }
                    }
                stepperRow(title: strings.bi("常规每段水量", "Water / Pour"), valueText: "\(waterPerPourMl) ml", value: $waterPerPourMl, range: 10...200, step: 5, accent: theme.water)
                Toggle(strings.bi("单独设置首段水量", "Custom First Pour Volume"), isOn: $useFirstPourMl)
                    .frame(minHeight: 48)
                    .tint(theme.primary)
                if useFirstPourMl {
                    stepperRow(title: strings.bi("首段水量", "First Pour"), valueText: "\(firstPourMl) ml", value: $firstPourMl, range: 10...200, step: 5, accent: theme.water)
                }
                stepperRow(title: strings.bi("注水流速", "Flow Rate"), valueText: String(format: "%.1f ml/s", Double(flowTenthsMlPerSec) / 10.0), value: $flowTenthsMlPerSec, range: 10...100, step: 1, accent: theme.flow)
                stepperRow(title: strings.bi("循环间隔 (秒)", "Cycle Interval"), valueText: "\(cycleEverySeconds) s", value: $cycleEverySeconds, range: 10...180, step: 5, accent: theme.ink)
                Toggle(strings.bi("单独设置首段间隔", "Custom First Cycle"), isOn: $useFirstCycleSeconds)
                    .frame(minHeight: 48)
                    .tint(theme.primary)
                if useFirstCycleSeconds {
                    stepperRow(title: strings.bi("首段间隔 (秒)", "First Cycle"), valueText: "\(firstCycleSeconds) s", value: $firstCycleSeconds, range: 10...180, step: 5, accent: theme.ink)
                }
                stepperRow(title: strings.bi("起始温度", "Start Temp"), valueText: "\(startTempC) °C", value: $startTempC, range: 75...105, step: 1, accent: theme.temperature)
                Toggle(strings.bi("后段变温", "Step-Down Later Temp"), isOn: $useLaterTempC)
                    .frame(minHeight: 48)
                    .tint(theme.primary)
                if useLaterTempC {
                    stepperRow(title: strings.bi("后段温度", "Later Temp"), valueText: "\(laterTempC) °C", value: $laterTempC, range: 75...105, step: 1, accent: theme.temperature)
                    stepperRow(title: strings.bi("从第几段开始变温", "Change at Pour"), valueText: "#\(changeAtPour)", value: $changeAtPour, range: 2...max(pours, 2), step: 1, accent: theme.temperature)
                }
                stepperRow(title: strings.bi("参考粉量", "Dose"), valueText: String(format: "%.1f g", Double(doseTenthsG) / 10.0), value: $doseTenthsG, range: 50...500, step: 5, accent: theme.weight)
            }
        }
    }

    private var customGroupCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("CUSTOM_GROUP (\(steps.count)/10)")
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    if steps.count < CurveSequenceDocument.maxGroupSteps {
                        Button {
                            showCloneFromCurveSheet = true
                        } label: {
                            Label(strings.bi("引入曲线", "From Library"), systemImage: "square.and.arrow.down")
                                .hoyiTypography(.navBottomLabel, weightOverride: 700)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 10)
                                .hoyiTouchTarget()
                                .background(Capsule().fill(theme.page))
                                .overlay(Capsule().stroke(theme.border, lineWidth: 1))
                        }
                        .buttonStyle(.plain)

                        Button {
                            let nextNum = steps.count + 1
                            steps.append(EditableStep(
                                stepName: "Pour \(nextNum) (60 mL)",
                                curve: Self.makeStepFlowCurve(name: "Pour \(nextNum)", tempC: 93, flowTenths: 35, volumeMl: 60),
                                repeatCount: 1,
                                restAfterSeconds: 12
                            ))
                        } label: {
                            Image(systemName: "plus")
                                .foregroundStyle(theme.onPrimary)
                                .hoyiTouchTarget()
                                .background(Circle().fill(theme.primary))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(strings.bi("添加步骤", "Add Step"))
                    }
                }

                stepperRow(
                    title: strings.bi("整组重复次数", "Group Repeat"),
                    valueText: "×\(groupRepeatCount)",
                    value: $groupRepeatCount,
                    range: 1...5,
                    step: 1,
                    accent: theme.primary
                )

                ForEach($steps) { $step in
                    let stepId = step.id
                    let currentIndex = steps.firstIndex(where: { $0.id == stepId })
                    let canMoveUp = (currentIndex ?? 0) > 0
                    let canMoveDown = currentIndex.map { $0 < steps.count - 1 } ?? false

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            TextField(strings.bi("步骤名", "Step Name"), text: $step.stepName)
                                .hoyiTypography(.action, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .padding(.horizontal, 10)
                                .frame(minHeight: 48)
                                .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                                .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))

                            if canMoveUp {
                                Button {
                                    guard let idx = steps.firstIndex(where: { $0.id == stepId }), idx > 0 else { return }
                                    steps.swapAt(idx, idx - 1)
                                } label: {
                                    Image(systemName: "arrow.up")
                                        .foregroundStyle(theme.ink)
                                        .hoyiTouchTarget()
                                }
                                .buttonStyle(.plain)
                            }
                            if canMoveDown {
                                Button {
                                    guard let idx = steps.firstIndex(where: { $0.id == stepId }), idx < steps.count - 1 else { return }
                                    steps.swapAt(idx, idx + 1)
                                } label: {
                                    Image(systemName: "arrow.down")
                                        .foregroundStyle(theme.ink)
                                        .hoyiTouchTarget()
                                }
                                .buttonStyle(.plain)
                            }
                            if steps.count > 1 {
                                Button {
                                    guard let idx = steps.firstIndex(where: { $0.id == stepId }), steps.count > 1 else { return }
                                    steps.remove(at: idx)
                                } label: {
                                    Image(systemName: "trash")
                                        .foregroundStyle(theme.alarm)
                                        .hoyiTouchTarget()
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        HStack(spacing: 10) {
                            CustomCurveSparklineView(document: step.curve)
                                .frame(width: 68, height: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(step.curve.temperatureC)°C · \(step.curve.assignedWaterTenthsMl / 10) ml · \(step.curve.controlMode.rawValue)")
                                    .hoyiTypography(.auxiliary)
                                    .foregroundStyle(theme.muted)
                            }
                            Spacer()
                            Button {
                                editingStepId = stepId
                            } label: {
                                Text(strings.bi("编辑曲线", "Edit Curve"))
                                    .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                                    .foregroundStyle(theme.primary)
                                    .padding(.horizontal, 10)
                                    .hoyiTouchTarget()
                                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.primary, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }

                        stepperRow(
                            title: strings.bi("步骤重复", "Repeat"),
                            valueText: "×\(step.repeatCount)",
                            value: $step.repeatCount,
                            range: 1...10,
                            step: 1,
                            accent: theme.ink
                        )

                        stepperRow(
                            title: strings.bi("段后静置（4–180s）", "Rest After (4–180s)"),
                            valueText: "\(step.restAfterSeconds) s",
                            value: $step.restAfterSeconds,
                            range: CurveSequenceDocument.minSettleSeconds...180,
                            step: 1,
                            accent: theme.flow
                        )
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                }
            }
        }
    }

    private var noteCard: some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(strings.bi("冲煮备注（可选）", "Brew Note (Optional)"))
                        .hoyiTypography(.action, weightOverride: 700)
                        .foregroundStyle(theme.ink)
                    Spacer()
                    Text("\(brewNote.utf16.count)/\(CurveSequenceDocument.maxBrewNoteChars)")
                        .hoyiTypography(.navBottomLabel)
                        .foregroundStyle(brewNote.utf16.count > CurveSequenceDocument.maxBrewNoteChars ? theme.alarm : theme.muted)
                        .monospacedDigit()
                }
                TextField(strings.bi("研磨度、滤杯与萃取提示", "Grind, dripper, or tasting hints"), text: $brewNote, axis: .vertical)
                    .lineLimit(2...5)
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.page))
                    .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    .onChange(of: brewNote) { _, newValue in
                        if newValue.utf16.count > CurveSequenceDocument.maxBrewNoteChars {
                            brewNote = Self.truncateUTF16(newValue, maxUnits: CurveSequenceDocument.maxBrewNoteChars)
                        }
                    }
            }
        }
    }

    private static func truncateUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var used = 0
        var end = value.startIndex
        for character in value {
            let cost = character.utf16.count
            if used + cost > maxUnits { break }
            used += cost
            end = value.index(after: end)
        }
        return String(value[..<end])
    }

    private func runBreakdownCard(runs: [CurveSequenceDocument.PlannedRun]) -> some View {
        cardContainer {
            VStack(alignment: .leading, spacing: 6) {
                Text(strings.bi("展开执行明细 (\(runs.count) 轮)", "Expanded Runs (\(runs.count))"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)

                if runs.isEmpty {
                    Text(strings.bi("当前参数无法生成有效执行序列", "Current parameters cannot build valid runs"))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                } else {
                    ForEach(runs, id: \.index) { run in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(run.maxPressureTenthsBar > 0 ? theme.pressure : theme.stageColors[run.index % theme.stageColors.count])
                                .frame(width: 8, height: 8)
                            Text("#\(run.index + 1) \(run.title)")
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                                .lineLimit(1)
                            Spacer()
                            Text("\(run.desiredTemperatureC)°C · \(run.plannedWaterMl) ml · ~\(run.estimatedPourSeconds)s\(run.minRestAfterSeconds > 0 ? " + \(run.minRestAfterSeconds)s" : "")")
                                .hoyiTypography(.navBottomLabel)
                                .foregroundStyle(run.maxPressureTenthsBar > 20 ? theme.alarm : theme.muted)
                                .monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    private func actionBar(doc: CurveSequenceDocument) -> some View {
        VStack(spacing: 10) {
            if isReadOnlyPreset {
                Button {
                    Task { await duplicatePresetAsCustom(doc) }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving { ProgressView().tint(theme.onPrimary) }
                        Text(strings.bi("复制为自定义序列", "Duplicate as Custom Sequence"))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .foregroundStyle(theme.onPrimary)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.primary))
                }
                .buttonStyle(.plain)
                .disabled(isSaving)

                if let onShare {
                    Button {
                        onShare(doc)
                    } label: {
                        Text(strings.bi("分享此预设海报", "Share Preset Poster"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                            .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: theme.controlRadius).stroke(theme.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            } else {
                Button {
                    Task { await saveSequence() }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving { ProgressView().tint(theme.onPrimary) }
                        Text(strings.bi("保存序列", "Save Sequence"))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .foregroundStyle(validationIssues.isEmpty && !isSaving ? theme.onPrimary : theme.onDisabled)
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                    .background(RoundedRectangle(cornerRadius: theme.controlRadius).fill(validationIssues.isEmpty && !isSaving ? theme.primary : theme.disabled))
                }
                .buttonStyle(.plain)
                .disabled(!validationIssues.isEmpty || isSaving)
                .accessibilityIdentifier("sequence_save_button")

                if original != nil {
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
    }

    private var cloneCurvePickerSheet: some View {
        NavigationStack {
            List {
                if store.customCurves.isEmpty {
                    Text(strings.bi("暂无已保存的自定义曲线，请先在曲线库新建。", "No custom curves yet. Create one from the library first."))
                        .hoyiTypography(.auxiliary)
                        .foregroundStyle(theme.muted)
                } else {
                    ForEach(store.customCurves.filter(\.isEditable), id: \.id) { curve in
                        Button {
                            let cloned = CustomCurveDocument(
                                id: CustomCurveDocument.newId(),
                                name: curve.name,
                                temperatureC: curve.temperatureC,
                                targetHundredthsGram: curve.targetHundredthsGram,
                                controlMode: curve.controlMode,
                                stages: curve.stages,
                                totalWaterLimitMl: curve.totalWaterLimitMl,
                                configuration: curve.configuration,
                                category: curve.category
                            )
                            steps.append(EditableStep(
                                sourceCurveId: curve.id,
                                stepName: curve.name,
                                curve: cloned,
                                repeatCount: 1,
                                restAfterSeconds: 12
                            ))
                            showCloneFromCurveSheet = false
                        } label: {
                            HStack {
                                CustomCurveSparklineView(document: curve)
                                    .frame(width: 56, height: 32)
                                VStack(alignment: .leading) {
                                    Text(curve.name)
                                        .hoyiTypography(.action, weightOverride: 500)
                                        .foregroundStyle(theme.ink)
                                    Text("\(curve.temperatureC)°C · \(curve.assignedWaterTenthsMl / 10) ml")
                                        .hoyiTypography(.auxiliary)
                                        .foregroundStyle(theme.muted)
                                }
                            }
                            .frame(minHeight: 48)
                        }
                    }
                }
            }
            .navigationTitle(strings.bi("从自定义曲线引入", "Pick Custom Curve"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) { showCloneFromCurveSheet = false }
                }
            }
        }
    }

    private func validationBanner(_ issues: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.alarm)
                Text(strings.bi("序列校验未通过", "Validation Issues"))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.alarm)
            }
            ForEach(issues, id: \.self) { issue in
                Text("• \(issue)")
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.ink)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.alarm, lineWidth: 1.5))
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill").foregroundStyle(theme.alarm)
            Text(message).hoyiTypography(.auxiliary).foregroundStyle(theme.ink)
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: theme.cardRadius).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: theme.cardRadius).stroke(theme.alarm, lineWidth: 1.5))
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

    private func saveSequence() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let doc = candidateDocument
            try await store.saveUserSequence(doc, expected: original)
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
            let saved = try await store.saveUserSequenceCopy(candidateDocument)
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func duplicatePresetAsCustom(_ preset: CurveSequenceDocument) async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let saved = try await store.saveUserSequenceCopy(preset)
            onSaved?(saved)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteSequence() async {
        guard let original else { return }
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            _ = try await store.deleteUserSequence(id: original.id, expected: original)
            onDeleted?()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
