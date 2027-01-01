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
        let gridColor = theme.hairlineColor
        let mutedColor = theme.muted
        let flowColor = theme.flow
        let pressureColor = theme.pressure
        let stageColors = theme.stageColors
        let maxWaterInt = max(runs.map(\.plannedWaterMl).max() ?? 0, 1)
        let totalSecInt = max(runs.reduce(0) { $0 + max($1.estimatedPourSeconds, 1) + max($1.minRestAfterSeconds, 0) }, 1)

        Canvas { context, size in
            let leftGutter: CGFloat = drawAxes ? 38 : 3
            let rightGutter: CGFloat = drawAxes ? 8 : 3
            let topGutter: CGFloat = drawAxes ? 8 : 3
            let bottomGutter: CGFloat = drawAxes ? 18 : 3
            let plot = CGRect(
                x: leftGutter,
                y: topGutter,
                width: max(size.width - leftGutter - rightGutter, 1),
                height: max(size.height - topGutter - bottomGutter, 1)
            )

            if drawAxes {
                for step in 0...2 {
                    let y = plot.minY + plot.height * CGFloat(step) / 2.0
                    var grid = Path()
                    grid.move(to: CGPoint(x: plot.minX, y: y))
                    grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    let style = step == 2
                        ? StrokeStyle(lineWidth: 0.75)
                        : StrokeStyle(lineWidth: 0.65, dash: [3, 3])
                    context.stroke(grid, with: .color(gridColor), style: style)
                }

                context.draw(
                    Text("\(maxWaterInt)ml").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plot.minX - 4, y: plot.minY + 4),
                    anchor: .trailing
                )
                context.draw(
                    Text("0").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plot.minX - 4, y: plot.maxY - 2),
                    anchor: .trailing
                )
                context.draw(
                    Text("0s").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plot.minX, y: plot.maxY + 10),
                    anchor: .leading
                )
                context.draw(
                    Text("\(totalSecInt)s").font(.system(size: 9, weight: .medium)).foregroundStyle(mutedColor),
                    at: CGPoint(x: plot.maxX, y: plot.maxY + 10),
                    anchor: .trailing
                )
            }

            guard !runs.isEmpty else { return }
            let totalSeconds = Double(totalSecInt)
            let maxWater = Double(maxWaterInt)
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
    var aiDraftBanner: String? = nil
    var customSaveAction: ((CurveSequenceDocument) async throws -> CurveSequenceDocument)? = nil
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
    @State private var stepperHapticTrigger: Int = 0

    init(
        store: AppShellStore,
        original: CurveSequenceDocument?,
        prefill: CurveSequenceDocument? = nil,
        preservePrefillId: Bool = false,
        aiDraftBanner: String? = nil,
        customSaveAction: ((CurveSequenceDocument) async throws -> CurveSequenceDocument)? = nil,
        onSaved: ((CurveSequenceDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil,
        onShare: ((CurveSequenceDocument) -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.aiDraftBanner = aiDraftBanner
        self.customSaveAction = customSaveAction
        self.onSaved = onSaved
        self.onDeleted = onDeleted
        self.onShare = onShare

        let seed = prefill ?? original ?? Self.defaultAutoPourSequence()
        _sequenceId = State(initialValue: (preservePrefillId ? prefill?.id : nil) ?? original?.id ?? seed.id)
        _isReadOnlyPreset = State(initialValue: (customSaveAction == nil && prefill == nil) ? (original?.isPreset ?? false) : false)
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
            if steps.contains(where: {
                $0.curve.isAdvancedMode
                    || $0.curve.isBuiltInPreset
                    || ($0.sourceCurveId.map(AdvancedCurveProfile.isPresetId) ?? false)
            }) {
                issues.append(HoyiV010Strings.string("curve_advanced_sequence_blocked", language: store.language))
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
                    if let aiDraftBanner {
                        aiDraftBannerCard(aiDraftBanner)
                    }

                    if isReadOnlyPreset {
                        presetReadOnlyCard(doc)
                    }

                    // Persistent channeling warning banner (NEVER transient toast!)
                    if highPressureRisk {
                        highPressureWarningBanner(maxPressureTenths: maxPressureTenths)
                    }

                    timelineCard(doc: doc, runs: runs).hoyiTypeBoundary()

                    if !isReadOnlyPreset {
                        if !validationIssues.isEmpty {
                            validationBanner(validationIssues)
                        }
                        if let errorMessage {
                            inlineErrorBanner(errorMessage)
                        }
                        basicsCard.hoyiTypeBoundary()
                        if mode == .autoPour {
                            autoPourCard.hoyiTypeBoundary()
                        } else {
                            customGroupCard.hoyiTypeBoundary()
                        }
                        noteCard.hoyiTypeBoundary()
                    } else if let note = CurveSequenceCatalog.preparationNote(for: doc) ?? doc.brewNote {
                        HoyiGroupedSection(
                            title: strings.bi("冲煮说明", "Brewing Notes"),
                            photoWallpaper: isPhotoWallpaper
                        ) {
                            Text(note)
                                .hoyiTypography(.auxiliary)
                                .foregroundStyle(theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    runBreakdownCard(runs: runs).hoyiTypeBoundary()
                    actionBar(doc: doc).hoyiTypeBoundary()
                }
                .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .hoyiReadableContentWidth(enabled: true)
            }
            .scrollDismissesKeyboard(.interactively)
            .hoyiTypeBoundary()
            .background(theme.page)
            .hoyiHaptic(.selection, trigger: stepperHapticTrigger)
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

    private func aiDraftBannerCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.tokens.waterFlow.color)
                .padding(.top, 2)
            Text(text)
                .hoyiTypography(.caption, weightOverride: 550)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        .accessibilityIdentifier("sequence_ai_draft_banner")
    }

    private func presetReadOnlyCard(_ doc: CurveSequenceDocument) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 16, weight: .medium))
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
        .hoyiSurface(.selectedCard, photoWallpaper: isPhotoWallpaper)
    }

    private func highPressureWarningBanner(maxPressureTenths: Int) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .medium))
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
        .hoyiSurface(.semanticWarning)
        .accessibilityIdentifier("sequence_high_pressure_warning")
    }

    private func timelineCard(doc: CurveSequenceDocument, runs: [CurveSequenceDocument.PlannedRun]) -> some View {
        let totalWater = runs.reduce(0) { $0 + $1.plannedWaterMl }
        let totalSec = runs.reduce(0) { $0 + $1.estimatedPourSeconds + $1.minRestAfterSeconds }

        return HoyiGroupedSection(
            title: strings.bi("序列时间线预览", "Sequence Timeline"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HStack {
                Spacer()
                Text("\(runs.count) \(strings.bi("段", "runs")) · \(totalWater) ml · ~\(totalSec)s")
                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
            }

            SequenceTimelinePreviewView(document: doc, showAxes: true)
                .frame(maxWidth: .infinity)
                .frame(height: 130)
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
        }
    }

    private var basicsCard: some View {
        HoyiGroupedSection(
            title: strings.bi("基础设置", "Basics"),
            photoWallpaper: isPhotoWallpaper
        ) {
            TextField(strings.bi("序列名称", "Sequence Name"), text: $name)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

            Picker(strings.bi("编排模式", "Mode"), selection: $mode) {
                Text(strings.bi("定时分段", "Auto Pour")).tag(CurveSequenceDocument.Mode.autoPour)
                Text(strings.bi("自由组合", "Custom Group")).tag(CurveSequenceDocument.Mode.customGroup)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 48)

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: strings.bi("总目标液重（0 为关闭）", "Total Target Weight (0 = off)"),
                value: $targetWeightTenthsG,
                range: 0...6000,
                step: 10,
                format: .tenths(unit: "g"),
                accent: theme.weight,
                accessibilityId: "sequence_target_weight"
            )
        }
    }

    private var autoPourCard: some View {
        HoyiGroupedSection(
            title: strings.bi("定时分段参数", "Auto Pour"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HoyiNumericStepperRow(
                title: strings.bi("注水段数", "Pours"),
                value: $pours,
                range: 2...10,
                step: 1,
                format: .integer(unit: ""),
                accent: theme.flow,
                accessibilityId: "sequence_pours"
            )
            .onChange(of: pours) { _, next in
                if changeAtPour > next { changeAtPour = next }
            }
            HoyiHairlineDivider()
            HoyiNumericStepperRow(
                title: strings.bi("常规每段水量", "Water / Pour"),
                value: $waterPerPourMl,
                range: 10...200,
                step: 5,
                format: .integer(unit: "ml"),
                accent: theme.water,
                accessibilityId: "sequence_water_per_pour"
            )
            HoyiHairlineDivider()
            Toggle(strings.bi("单独设置首段水量", "Custom First Pour Volume"), isOn: $useFirstPourMl)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .frame(minHeight: 48)
                .tint(theme.switchOn)
            if useFirstPourMl {
                HoyiNumericStepperRow(
                    title: strings.bi("首段水量", "First Pour"),
                    value: $firstPourMl,
                    range: 10...200,
                    step: 5,
                    format: .integer(unit: "ml"),
                    accent: theme.water,
                    accessibilityId: "sequence_first_pour"
                )
            }
            HoyiHairlineDivider()
            HoyiNumericStepperRow(
                title: strings.bi("注水流速", "Flow Rate"),
                value: $flowTenthsMlPerSec,
                range: 10...100,
                step: 1,
                format: .tenths(unit: "ml/s"),
                accent: theme.flow,
                accessibilityId: "sequence_flow_rate"
            )
            HoyiHairlineDivider()
            HoyiNumericStepperRow(
                title: strings.bi("循环间隔 (秒)", "Cycle Interval"),
                value: $cycleEverySeconds,
                range: 10...180,
                step: 5,
                format: .integer(unit: "s"),
                accent: theme.ink,
                accessibilityId: "sequence_cycle_interval"
            )
            HoyiHairlineDivider()
            Toggle(strings.bi("单独设置首段间隔", "Custom First Cycle"), isOn: $useFirstCycleSeconds)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .frame(minHeight: 48)
                .tint(theme.switchOn)
            if useFirstCycleSeconds {
                HoyiNumericStepperRow(
                    title: strings.bi("首段间隔 (秒)", "First Cycle"),
                    value: $firstCycleSeconds,
                    range: 10...180,
                    step: 5,
                    format: .integer(unit: "s"),
                    accent: theme.ink,
                    accessibilityId: "sequence_first_cycle"
                )
            }
            HoyiHairlineDivider()
            HoyiNumericStepperRow(
                title: strings.bi("起始温度", "Start Temp"),
                value: $startTempC,
                range: 75...105,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "sequence_start_temp"
            )
            HoyiHairlineDivider()
            Toggle(strings.bi("后段变温", "Step-Down Later Temp"), isOn: $useLaterTempC)
                .hoyiTypography(.auxiliary, weightOverride: 500)
                .frame(minHeight: 48)
                .tint(theme.switchOn)
            if useLaterTempC {
                HoyiNumericStepperRow(
                    title: strings.bi("后段温度", "Later Temp"),
                    value: $laterTempC,
                    range: 75...105,
                    step: 1,
                    format: .integer(unit: "°C"),
                    accent: theme.temperature,
                    accessibilityId: "sequence_later_temp"
                )
                HoyiNumericStepperRow(
                    title: strings.bi("从第几段开始变温", "Change at Pour"),
                    value: $changeAtPour,
                    range: 2...max(pours, 2),
                    step: 1,
                    format: .integer(unit: "", prefix: "#"),
                    accent: theme.temperature,
                    accessibilityId: "sequence_change_at_pour"
                )
            }
            HoyiHairlineDivider()
            HoyiNumericStepperRow(
                title: strings.bi("参考粉量", "Dose"),
                value: $doseTenthsG,
                range: 50...500,
                step: 5,
                format: .tenths(unit: "g"),
                accent: theme.weight,
                accessibilityId: "sequence_dose"
            )
        }
    }

    private var customGroupCard: some View {
        HoyiGroupedSection(
            title: strings.bi("自由组合步骤 (\(steps.count)/10)", "Steps (\(steps.count)/10)"),
            photoWallpaper: isPhotoWallpaper
        ) {
            if steps.count < CurveSequenceDocument.maxGroupSteps {
                HStack(spacing: 8) {
                    Spacer()
                    Button {
                        showCloneFromCurveSheet = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 13, weight: .medium))
                            Text(strings.bi("引入曲线", "From Library"))
                                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        }
                        .padding(.horizontal, 12)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiSubtle(shape: .capsule))

                    Button {
                        let nextNum = steps.count + 1
                        steps.append(EditableStep(
                            stepName: "Pour \(nextNum) (60 mL)",
                            curve: Self.makeStepFlowCurve(name: "Pour \(nextNum)", tempC: 93, flowTenths: 35, volumeMl: 60),
                            repeatCount: 1,
                            restAfterSeconds: 12
                        ))
                        stepperHapticTrigger &+= 1
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .circle))
                    .accessibilityLabel(strings.bi("添加步骤", "Add Step"))
                }
            }

            HoyiNumericStepperRow(
                title: strings.bi("整组重复次数", "Group Repeat"),
                value: $groupRepeatCount,
                range: 1...5,
                step: 1,
                format: .integer(unit: "", prefix: "×"),
                accent: theme.primary,
                accessibilityId: "sequence_group_repeat"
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
                            .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

                        if canMoveUp {
                            Button {
                                guard let idx = steps.firstIndex(where: { $0.id == stepId }), idx > 0 else { return }
                                steps.swapAt(idx, idx - 1)
                            } label: {
                                Image(systemName: "arrow.up")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(theme.ink)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiChrome)
                        }
                        if canMoveDown {
                            Button {
                                guard let idx = steps.firstIndex(where: { $0.id == stepId }), idx < steps.count - 1 else { return }
                                steps.swapAt(idx, idx + 1)
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(theme.ink)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiChrome)
                        }
                        if steps.count > 1 {
                            Button {
                                guard let idx = steps.firstIndex(where: { $0.id == stepId }), steps.count > 1 else { return }
                                steps.remove(at: idx)
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                        }
                    }

                    HStack(spacing: 10) {
                        CustomCurveSparklineView(document: step.curve)
                            .frame(width: 68, height: 38)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.curve.temperatureC)°C · \(step.curve.assignedWaterTenthsMl / 10) ml · \(step.curve.controlMode == .flow ? strings.bi("流控", "Flow") : strings.bi("压控", "Pressure"))")
                                .hoyiTypography(.caption, singleLine: true)
                                .foregroundStyle(theme.muted)
                                .monospacedDigit()
                        }
                        Spacer()
                        Button {
                            editingStepId = stepId
                        } label: {
                            Text(strings.bi("编辑曲线", "Edit Curve"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                    }

                    HoyiNumericStepperRow(
                        title: strings.bi("步骤重复", "Repeat"),
                        value: $step.repeatCount,
                        range: 1...10,
                        step: 1,
                        format: .integer(unit: "", prefix: "×"),
                        accent: theme.ink,
                        accessibilityId: "sequence_step_\(currentIndex ?? 0)_repeat"
                    )

                    HoyiNumericStepperRow(
                        title: strings.bi("段后静置（4–180s）", "Rest After (4–180s)"),
                        value: $step.restAfterSeconds,
                        range: CurveSequenceDocument.minSettleSeconds...180,
                        step: 1,
                        format: .integer(unit: "s"),
                        accent: theme.flow,
                        accessibilityId: "sequence_step_\(currentIndex ?? 0)_rest"
                    )
                }
                .padding(12)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            }
        }
    }

    private var noteCard: some View {
        HoyiGroupedSection(
            title: strings.bi("冲煮备注（可选）", "Brew Note (Optional)"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HStack {
                Spacer()
                Text("\(brewNote.utf16.count)/\(CurveSequenceDocument.maxBrewNoteChars)")
                    .hoyiTypography(.caption, singleLine: true)
                    .foregroundStyle(brewNote.utf16.count > CurveSequenceDocument.maxBrewNoteChars ? theme.alarm : theme.muted)
                    .monospacedDigit()
            }
            TextField(strings.bi("研磨度、滤杯与萃取提示", "Grind, dripper, or tasting hints"), text: $brewNote, axis: .vertical)
                .lineLimit(2...5)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .padding(10)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                .onChange(of: brewNote) { _, newValue in
                    if newValue.utf16.count > CurveSequenceDocument.maxBrewNoteChars {
                        brewNote = Self.truncateUTF16(newValue, maxUnits: CurveSequenceDocument.maxBrewNoteChars)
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
        HoyiGroupedSection(
            title: strings.bi("展开执行明细 (\(runs.count) 轮)", "Expanded Runs (\(runs.count))"),
            photoWallpaper: isPhotoWallpaper
        ) {
            if runs.isEmpty {
                Text(strings.bi("当前参数无法生成有效执行序列", "Current parameters cannot build valid runs"))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
            } else {
                ForEach(runs, id: \.index) { run in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(run.maxPressureTenthsBar > 0 ? theme.pressure : theme.stageColors[run.index % theme.stageColors.count])
                            .frame(width: 4, height: 16)
                        Text("#\(run.index + 1) \(run.title)")
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("\(run.desiredTemperatureC)°C · \(run.plannedWaterMl) ml · ~\(run.estimatedPourSeconds)s\(run.minRestAfterSeconds > 0 ? " + \(run.minRestAfterSeconds)s" : "")")
                            .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                            .foregroundStyle(run.maxPressureTenthsBar > 20 ? theme.alarm : theme.muted)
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
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isSaving)

                if let onShare {
                    Button {
                        onShare(doc)
                    } label: {
                        Text(strings.bi("分享此预设海报", "Share Preset Poster"))
                            .hoyiTypography(.action, weightOverride: 500)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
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
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(!validationIssues.isEmpty || isSaving)
                .accessibilityIdentifier("sequence_save_button")

                if original != nil && customSaveAction == nil {
                    HStack(spacing: 10) {
                        Button {
                            Task { await saveCopy() }
                        } label: {
                            Text(strings.bi("另存为副本", "Save Copy"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                        .disabled(!validationIssues.isEmpty || isSaving)

                        Button {
                            confirmDelete = true
                        } label: {
                            Text(strings.bi("删除", "Delete"))
                                .hoyiTypography(.action, weightOverride: 500)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                        .disabled(isSaving)
                    }
                }
            }
        }
    }

    private var eligibleCurvesForSequence: [CustomCurveDocument] {
        store.customCurves.filter { curve in
            guard curve.isEditable, !curve.isAdvancedMode, !curve.isBuiltInPreset else {
                return false
            }
            let item = CurveLibraryItem(
                id: curve.id,
                name: curve.name,
                category: curve.category ?? "local-draft",
                details: "",
                controlProfile: nil,
                customDocument: curve
            )
            return !store.isAdvancedCurveBlockedForSequence(item)
        }
    }

    private var hasExcludedAdvancedCurves: Bool {
        store.customCurves.contains { $0.isAdvancedMode || $0.isBuiltInPreset }
            || !store.builtInAdvancedPresetDocuments.isEmpty
    }

    private var cloneCurvePickerSheet: some View {
        let candidates = eligibleCurvesForSequence
        return NavigationStack {
            List {
                if candidates.isEmpty {
                    Text(strings.bi(
                        "暂无可引入的传统自定义曲线（1–4 段），请先在曲线库新建。",
                        "No eligible classic custom curves (1–4 stages) yet. Create one from the library first."
                    ))
                    .hoyiTypography(.auxiliary)
                    .foregroundStyle(theme.muted)
                } else {
                    ForEach(candidates, id: \.id) { curve in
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
                                    Text(verbatim: "\(curve.temperatureC)°C · \(curve.assignedWaterTenthsMl / 10) ml")
                                        .hoyiTypography(.auxiliary)
                                        .foregroundStyle(theme.muted)
                                }
                            }
                            .frame(minHeight: 48)
                        }
                    }
                }

                if hasExcludedAdvancedCurves {
                    Section {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.muted)
                                .padding(.top, 2)
                            Text(HoyiV010Strings.string("curve_advanced_sequence_blocked", language: store.language))
                                .hoyiTypography(.caption)
                                .foregroundStyle(theme.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .navigationTitle(strings.bi("从自定义曲线引入", "Pick Custom Curve"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) { showCloneFromCurveSheet = false }
                        .hoyiTouchTarget()
                }
            }
        }
        .hoyiTypeBoundary()
    }

    private func validationBanner(_ issues: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .medium))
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
        .hoyiSurface(.semanticAlarm)
    }

    private func inlineErrorBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.alarm)
            Text(message)
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(12)
        .hoyiSurface(.semanticAlarm)
    }

    private func saveSequence() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let doc = candidateDocument
            if let customSaveAction {
                let saved = try await customSaveAction(doc)
                onSaved?(saved)
                dismiss()
            } else {
                try await store.saveUserSequence(doc, expected: original)
                onSaved?(doc)
                dismiss()
            }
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
