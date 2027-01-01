import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Live SwiftUI `Canvas` sparkline for any `CustomCurveDocument` (Schema 1/2/3 traditional
/// or Schema 4 advanced 1–20 stages). Delegates to shared `CurveStageSparklineView` for smooth
/// Fritsch–Carlson splines, seamless area fills, C¹ hybrid pressure↔flow gradient bridges,
/// locked semantic colors, dashed follow-pressure/bloom strokes, stage cut annotations,
/// and optional non-scrolling tap-to-select stage navigation.
struct CustomCurveSparklineView: View {
    let document: CustomCurveDocument
    var showAxes: Bool = false
    var showAreaFill: Bool = false
    var selectedStageIndex: Int? = nil
    var highlightedStageIndices: Set<Int> = []
    var onSelectStage: ((Int) -> Void)? = nil

    var body: some View {
        let stages = CurveStageSplinePlanner.stages(from: document)
        let isFlowPrimary: Bool = document.advancedProfile.map { $0.hasFlow && !$0.hasPressure }
            ?? (document.controlMode == .flow || document.controlMode == .flowRaw)
        let waterMl: Int = document.advancedProfile?.totalSafetyWaterBudgetMl
            ?? (document.assignedWaterTenthsMl / 10)
        CurveStageSparklineView(
            stages: stages,
            totalWaterMl: waterMl,
            showAxes: showAxes,
            showAreaFill: showAreaFill,
            hasFlowFallback: isFlowPrimary,
            selectedStageIndex: selectedStageIndex,
            highlightedStageIndices: highlightedStageIndices,
            onSelectStage: onSelectStage
        )
    }
}

/// Dual-mode custom curve editor supporting Semantic Wizard (`语义向导`) and
/// Professional Stages (`专业分段`: Classic Pressure, Advanced Pressure, and Flow Control),
/// with tap-to-select live sparkline preview, real-time protocol validation, and three-way
/// HOYI.AI recommendation & draft review handoff.
struct CustomCurveEditorView: View {
    private enum EditorExperience: String, CaseIterable, Identifiable {
        case semantic
        case professional

        var id: String { rawValue }
    }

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
    var aiDraftBanner: String? = nil
    var customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil
    var onSwitchToAdvanced: ((CustomCurveDocument) -> Void)? = nil
    var onSaved: ((CustomCurveDocument) -> Void)?
    var onDeleted: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var curveId: String
    @State private var name: String
    @State private var category: String
    @State private var editorExperience: EditorExperience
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

    @State private var semanticExtraction: CurveSemanticExtraction
    @State private var semanticParameters: CurveSemanticParameters
    @State private var semanticHasUserEdited: Bool = false
    @State private var selectedStageIndex: Int? = nil
    @State private var showAiUnconfiguredNotice: Bool = false

    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var confirmDelete: Bool = false
    @State private var stepperHapticTrigger: Int = 0

    private let categoryOptions: [String] = ["", "深烘", "中烘", "浅烘", "超萃"]

    init(
        store: AppShellStore,
        original: CustomCurveDocument?,
        prefill: CustomCurveDocument? = nil,
        preservePrefillId: Bool = false,
        isEmbeddedStepEditor: Bool = false,
        aiDraftBanner: String? = nil,
        customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil,
        onSwitchToAdvanced: ((CustomCurveDocument) -> Void)? = nil,
        onSaved: ((CustomCurveDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.isEmbeddedStepEditor = isEmbeddedStepEditor
        self.aiDraftBanner = aiDraftBanner
        self.customSaveAction = customSaveAction
        self.onSwitchToAdvanced = onSwitchToAdvanced
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        let isFreshBlankCurve = (prefill == nil && original == nil && !isEmbeddedStepEditor)
        let resolvedId = (preservePrefillId ? prefill?.id : nil) ?? original?.id ?? CustomCurveDocument.newId()
        let seed: CustomCurveDocument
        if isFreshBlankCurve {
            let defaultStyle = CurveSemanticStyle.classicNineBar
            seed = CurveSemanticProfile.compile(
                defaultStyle.defaultParameters,
                id: resolvedId,
                name: defaultStyle.defaultCurveName(zh: store.language == .chinese),
                category: defaultStyle.defaultCategory
            )
        } else {
            seed = prefill ?? original ?? Self.defaultFlowCurve()
        }

        _curveId = State(initialValue: resolvedId)
        _name = State(initialValue: seed.name)
        _category = State(initialValue: seed.category ?? "")
        _isReadOnlyFlowRaw = State(initialValue: seed.controlMode == .flowRaw)
        _editorExperience = State(initialValue: isFreshBlankCurve ? .semantic : .professional)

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

        let extracted = CurveSemanticProfile.extract(from: seed)
        _semanticExtraction = State(initialValue: extracted)
        _semanticParameters = State(initialValue: extracted.parameters)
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

    private var highlightedStageIndices: Set<Int> {
        guard let selectedStageIndex, stages.indices.contains(selectedStageIndex) else {
            return []
        }
        switch editorExperience {
        case .professional:
            return [selectedStageIndex]
        case .semantic:
            let section = CurveSemanticProfile.semanticSection(
                forStageIndex: selectedStageIndex,
                stageCount: stages.count
            )
            let mapped = CurveSemanticProfile.stageIndices(for: section, stageCount: stages.count)
            return Set(mapped.isEmpty ? [selectedStageIndex] : mapped)
        }
    }

    private var highlightedSemanticSection: CurveSemanticSection? {
        guard editorExperience == .semantic,
              let selectedStageIndex,
              stages.indices.contains(selectedStageIndex) else {
            return nil
        }
        return CurveSemanticProfile.semanticSection(
            forStageIndex: selectedStageIndex,
            stageCount: stages.count
        )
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
                            "流量曲线需 2–4 段，流速 1.0–10.0 mL/s，首段压力 0.5–10.0 bar，每段水量 1–999 mL。",
                            "Flow curves need 2–4 stages, 1.0–10.0 mL/s flow, 0.5–10.0 bar stage-1 pressure, and 1–999 mL per stage."
                        ))
                    } else {
                        issues.append(strings.bi(
                            "进阶压力曲线需 2–4 段，首段 0.5–12.0 bar，后续段 1.0–12.0 bar，每段水量 1–999 mL。",
                            "Advanced pressure curves need 2–4 stages (stage 1: 0.5–12.0 bar, later: 1.0–12.0 bar, 1–999 mL each)."
                        ))
                    }
                }
            } else {
                issues.append(
                    mode == .flow
                        ? strings.bi(
                            "流量曲线参数超出支持范围（需 2–4 段，流速 1.0–10.0 mL/s，首段压力 0.5–10.0 bar，每段水量 1–999 mL）。",
                            "Flow parameters are out of range (2–4 stages, 1.0–10.0 mL/s flow, 0.5–10.0 bar stage-1 pressure, 1–999 mL each)."
                        )
                        : strings.bi(
                            "进阶压力参数超出支持范围（需 2–4 段，首段 0.5–12.0 bar，后续段 1.0–12.0 bar，每段水量 1–999 mL）。",
                            "Advanced pressure parameters are out of range (2–4 stages, stage 1: 0.5–12.0 bar, later: 1.0–12.0 bar, 1–999 mL each)."
                        )
                )
            }
        } else {
            if let profile = CustomPressureCurveAdapter.profile(doc, scaleConnected: false, slot: 7) {
                if !CustomPressureStartPolicy.permits(profile.parameters) {
                    issues.append(strings.bi(
                        "压力曲线参数超出支持范围，请检查各段压力与水量。",
                        "Pressure curve parameters are outside supported limits."
                    ))
                }
            } else {
                issues.append(strings.bi(
                    "压力曲线参数无效，请检查各段设置。",
                    "Invalid pressure curve settings."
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
            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let aiDraftBanner {
                            aiDraftBannerCard(aiDraftBanner)
                        }

                        if isReadOnlyFlowRaw {
                            readOnlyNoticeCard
                        } else {
                            experiencePickerBar.hoyiTypeBoundary()
                        }

                        previewCard(scrollProxy: scrollProxy).hoyiTypeBoundary()

                        if !isReadOnlyFlowRaw {
                            if !validationIssues.isEmpty {
                                validationBanner(issues: validationIssues)
                            }
                            if let errorMessage {
                                inlineErrorBanner(errorMessage)
                            }
                            if !isEmbeddedStepEditor {
                                aiAssistantCard.hoyiTypeBoundary()
                            }
                            basicsCard.hoyiTypeBoundary()

                            if editorExperience == .semantic {
                                CurveSemanticEditorSection(
                                    parameters: semanticParameters,
                                    isApproximate: semanticExtraction.isApproximate,
                                    hasUserEditedSemantic: semanticHasUserEdited,
                                    highlightedSection: highlightedSemanticSection,
                                    defaultDoseGrams: store.currentDefaultDoseGrams,
                                    defaultBeanName: store.currentDefaultDoseBeanName,
                                    photoWallpaper: isPhotoWallpaper,
                                    onSelectStyle: { style in
                                        applySemanticStyleSelection(style)
                                    },
                                    onSemanticEdit: { updated in
                                        applySemanticParameters(updated)
                                    }
                                )
                            } else {
                                modeCard.hoyiTypeBoundary()
                                stagesCard.hoyiTypeBoundary()
                                advancedCard.hoyiTypeBoundary()
                            }

                            actionBar.hoyiTypeBoundary()
                        }
                    }
                    .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
                    .hoyiReadableContentWidth(enabled: true)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .hoyiHaptic(.selection, trigger: stepperHapticTrigger)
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
                if !isReadOnlyFlowRaw && !isEmbeddedStepEditor {
                    ToolbarItem(placement: .primaryAction) {
                        CurveEditorModeSegmentedCapsule(
                            isAdvanced: false,
                            language: store.language,
                            disabled: isSaving,
                            traditionalAccessibilityId: nil,
                            advancedAccessibilityId: "custom_curve_upgrade_to_advanced_button",
                            onSelectTraditional: {},
                            onSelectAdvanced: {
                                upgradeCurrentDraftToAdvanced()
                            }
                        )
                        .hoyiTypeBoundary()
                    }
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
        .interactiveDismissDisabled(true)
    }

    // MARK: - Top Experience Mode Switcher

    private var experiencePickerBar: some View {
        Picker(strings.bi("编辑视图", "Editor View"), selection: $editorExperience) {
            Text(strings.bi("语义向导", "Semantic Wizard")).tag(EditorExperience.semantic)
            Text(strings.bi("专业分段", "Pro Stages")).tag(EditorExperience.professional)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
        .accessibilityIdentifier("custom_curve_editor_experience_picker")
        .onChange(of: editorExperience) { _, next in
            stepperHapticTrigger &+= 1
            if next == .semantic {
                syncSemanticFromCanonicalDocument()
            }
            clampSelectedStageIndex()
        }
    }

    private func upgradeCurrentDraftToAdvanced() {
        errorMessage = nil
        stepperHapticTrigger &+= 1
        let doc = candidateDocument
        do {
            let profile = try AdvancedCurveMapper.fromTraditional(doc)
            let upgraded = CustomCurveDocument(
                id: doc.id,
                name: doc.name,
                temperatureC: doc.temperatureC,
                targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
                controlMode: (profile.hasFlow && !profile.hasPressure) ? .flow : .pressure,
                stages: profile.legacySummaryStages(),
                totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
                configuration: nil,
                category: doc.category,
                advancedProfile: profile
            )
            try upgraded.validate()
            if let onSwitchToAdvanced {
                onSwitchToAdvanced(upgraded)
            } else {
                Task {
                    isSaving = true
                    defer { isSaving = false }
                    do {
                        let saved = try await store.convertTraditionalToAdvanced(doc)
                        onSaved?(saved)
                        dismiss()
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - HOYI.AI Recommendation & Review Strip

    private var aiAssistantCard: some View {
        let beanName = store.activeCurveAiBeanContext?.beanName
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.pressure)
                Text(strings.bi("HOYI.AI 曲线助手", "HOYI.AI Curve Assistant"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                if let beanName, !beanName.isEmpty {
                    Text(beanName)
                        .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                Button {
                    triggerAiBeanRecommendation()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "leaf.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(strings.bi("按豆推荐曲线", "Recommend for Bean"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("custom_curve_ai_recommend_button")

                Button {
                    triggerAiDraftReview()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 12, weight: .semibold))
                        Text(strings.bi("AI 复核当前草稿", "AI Review Draft"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxWidth: .infinity)
                    .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .accessibilityIdentifier("custom_curve_ai_review_button")
            }

            if showAiUnconfiguredNotice && !store.isAiReadyForCurveHandoff {
                VStack(alignment: .leading, spacing: 8) {
                    Text(strings.bi(
                        "尚未配置 HOYI.AI 密钥。离线可继续使用语义向导与点图切段，如需 AI 推荐或复核请先配置模型。",
                        "No HOYI.AI API key is configured yet. Semantic wizard and chart tap work offline; configure a provider to use AI recommendations."
                    ))
                    .hoyiTypography(.navBottomLabel)
                    .foregroundStyle(theme.ink)
                    .fixedSize(horizontal: false, vertical: true)

                    Button {
                        if !store.handoffOpenAiProviderSettingsFromCurveEditor(fromPresentedEditor: true) {
                            dismiss()
                        }
                    } label: {
                        Text(strings.bi("前往配置 HOYI.AI", "Configure HOYI.AI"))
                            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                            .frame(maxWidth: .infinity)
                            .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.innerCellRadius)))
                    .accessibilityIdentifier("custom_curve_ai_configure_button")
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.semanticWarning, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
                .accessibilityIdentifier("custom_curve_ai_unconfigured_notice")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.groupedCardRadius, photoWallpaper: isPhotoWallpaper)
    }

    private func aiDraftBannerCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(theme.pressure)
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
        .accessibilityIdentifier("custom_curve_ai_draft_banner")
    }

    private var readOnlyNoticeCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.preheatAmber)
            Text(strings.bi(
                "此流量曲线为只读格式，可预览或分享，暂不支持直接编辑。",
                "This flow curve is read-only. You can preview or share it, but not edit it."
            ))
            .hoyiTypography(.auxiliary)
            .foregroundStyle(theme.ink)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.semanticWarning)
    }

    private func previewCard(scrollProxy: ScrollViewProxy) -> some View {
        let doc = candidateDocument
        return HoyiGroupedSection(
            title: strings.bi("曲线实时预览", "Live Profile Preview"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HStack {
                HStack(spacing: 12) {
                    legendChip(label: strings.bi("压力 (bar)", "Pressure (bar)"), color: theme.pressure)
                    legendChip(label: strings.bi("流速 (ml/s)", "Flow (ml/s)"), color: theme.flow)
                }
                Spacer()
                Text(validationIssues.isEmpty ? strings.bi("校验通过", "Valid") : strings.bi("待修正", "Needs Fix"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(validationIssues.isEmpty ? theme.success : theme.alarm)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill((validationIssues.isEmpty ? theme.success : theme.alarm).opacity(theme.isDark ? 0.20 : 0.12)))
            }

            CustomCurveSparklineView(
                document: doc,
                showAxes: true,
                selectedStageIndex: selectedStageIndex,
                highlightedStageIndices: highlightedStageIndices,
                onSelectStage: isReadOnlyFlowRaw ? nil : { index in
                    handleSparklineStageTap(index, scrollProxy: scrollProxy)
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 156)
            .padding(10)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

            HStack(spacing: 8) {
                if !isReadOnlyFlowRaw {
                    if let idx = selectedStageIndex, stages.indices.contains(idx) {
                        Text(verbatim: strings.bi("已选第 \(idx + 1) 段", "Stage \(idx + 1) Selected"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                            .foregroundStyle(theme.pressure)
                    } else {
                        Text(strings.bi("点预览图可快速跳至对应段", "Tap chart to jump to a stage"))
                            .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                            .foregroundStyle(theme.muted)
                    }
                }
                Spacer(minLength: 4)
                Text(verbatim: "\(temperatureC)°C · \(assignedWaterMl) ml")
                    .hoyiNumericReadout(.auxiliary, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private func validationBanner(issues: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .medium))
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

    private var basicsCard: some View {
        HoyiGroupedSection(
            title: strings.bi("基础参数", "Basics"),
            photoWallpaper: isPhotoWallpaper
        ) {
            TextField(strings.bi("曲线名称", "Curve Name"), text: $name)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

            if !isEmbeddedStepEditor {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(categoryOptions, id: \.self) { cat in
                            let selected = category == cat
                            let label = cat.isEmpty
                                ? AdvancedCurveEditorCopyPolicy.uncategorizedLabel(language: store.language)
                                : localizedCategory(cat)
                            Button {
                                category = cat
                                stepperHapticTrigger &+= 1
                            } label: {
                                Text(label)
                                    .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                    .padding(.horizontal, 12)
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        }
                    }
                }
            }

            if editorExperience == .professional {
                HoyiHairlineDivider()

                HoyiNumericStepperRow(
                    title: AdvancedCurveEditorCopyPolicy.bentoTemperatureLabel(language: store.language),
                    value: $temperatureC,
                    range: CustomCurveDocument.temperatureRange,
                    step: 1,
                    format: .integer(unit: "°C"),
                    accent: theme.temperature,
                    accessibilityId: "custom_curve_temperature"
                )

                HoyiHairlineDivider()

                HoyiNumericStepperRow(
                    title: strings.bi("目标液重（0 为关闭）", "Target Weight (0 = off)"),
                    value: $targetWeightTenthsG,
                    range: 0...2000,
                    step: 5,
                    format: .tenths(unit: "g"),
                    accent: theme.weight,
                    accessibilityId: "custom_curve_target_weight"
                )
            }
        }
    }

    private var modeCard: some View {
        let modeDescription = mode == .flow
            ? strings.bi("支持 2–4 段流速控制与预浸泡。", "Supports 2–4 flow stages with preinfusion.")
            : (mode == .pressureAdvanced
                ? strings.bi("支持 2–4 段压力控制、预浸泡、首段时长与停秤补偿。", "Supports 2–4 pressure stages, preinfusion, stage-1 duration, and scale offset.")
                : strings.bi("支持 1–4 段经典压力控制，可绑定首页快捷位。", "Supports 1–4 classic pressure stages and Home preset slots."))
        return HoyiGroupedSection(
            title: strings.bi("控制方式", "Control Mode"),
            footer: modeDescription,
            photoWallpaper: isPhotoWallpaper
        ) {
            Picker(strings.bi("模式", "Mode"), selection: $mode) {
                Text(strings.bi("经典压力", "Classic Pressure")).tag(EditorMode.pressureLegacy)
                Text(strings.bi("进阶压力", "Advanced Pressure")).tag(EditorMode.pressureAdvanced)
                Text(strings.bi("变流控制", "Flow Control")).tag(EditorMode.flow)
            }
            .pickerStyle(.segmented)
            .frame(minHeight: 48)
            .onChange(of: mode) { _, next in
                applyModeChange(next)
            }
        }
    }

    private var stagesCard: some View {
        let minStages = (mode == .pressureLegacy) ? 1 : 2
        return HoyiGroupedSection(
            title: strings.bi("分段参数 (\(stages.count)/4)", "Stages (\(stages.count)/4)"),
            photoWallpaper: isPhotoWallpaper
        ) {
            if stages.count < 4 {
                HStack {
                    Spacer()
                    Button {
                        let flowNext = mode == .flow
                        stages.append(EditableStage(target: flowNext ? 35 : 60, waterMl: 30))
                        selectedStageIndex = stages.count - 1
                        stepperHapticTrigger &+= 1
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .bold))
                            Text(strings.bi("添加段", "Add Stage"))
                                .hoyiTypography(.navRailCompactLabel, weightOverride: 700)
                        }
                        .padding(.horizontal, 14)
                        .hoyiTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .capsule))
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
                let isSelected = selectedStageIndex == index

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(stageColor)
                            .frame(width: 4, height: 16)
                        Text(verbatim: strings.bi("阶段 \(index + 1) · \(isFlow ? "流速" : "压力")", "Stage \(index + 1) · \(isFlow ? "Flow" : "Pressure")"))
                            .hoyiTypography(.auxiliary, weightOverride: 700)
                            .foregroundStyle(isSelected ? stageColor : theme.ink)
                        Spacer()
                        if stages.count > minStages {
                            Button {
                                guard let idx = stages.firstIndex(where: { $0.id == stageId }), stages.count > minStages else { return }
                                stages.remove(at: idx)
                                clampSelectedStageIndex()
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 14, weight: .medium))
                                    .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                            .accessibilityLabel(strings.bi("删除阶段 \(index + 1)", "Remove Stage \(index + 1)"))
                        }
                    }

                    HoyiNumericStepperRow(
                        title: isFlow ? strings.bi("目标流速", "Target Flow") : strings.bi("目标压力", "Target Pressure"),
                        value: $stage.target,
                        range: targetRange,
                        step: 1,
                        format: .tenths(unit: unit),
                        accent: isFlow ? theme.flow : theme.pressure,
                        accessibilityId: "custom_curve_stage_\(index)_target"
                    )

                    HoyiNumericStepperRow(
                        title: strings.bi("阶段水量", "Stage Water"),
                        value: $stage.waterMl,
                        range: waterMin...waterMax,
                        step: 5,
                        format: .integer(unit: "ml"),
                        accent: theme.water,
                        accessibilityId: "custom_curve_stage_\(index)_water"
                    )
                }
                .padding(12)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                            .strokeBorder(stageColor, lineWidth: 1.8)
                            .allowsHitTesting(false)
                    }
                }
                .id("curve_pro_stage_\(index)")
            }
        }
    }

    private var advancedCard: some View {
        HoyiGroupedSection(
            title: strings.bi("水量上限与高级选项", "Water Limit & Advanced"),
            photoWallpaper: isPhotoWallpaper
        ) {
            Toggle(isOn: $useExplicitWaterLimit) {
                Text(strings.bi("指定总水量上限", "Override Total Water Limit"))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
            }
            .frame(minHeight: 48)
            .tint(theme.switchOn)

            if useExplicitWaterLimit {
                HoyiHairlineDivider()
                HoyiNumericStepperRow(
                    title: strings.bi("总水量上限", "Max Water"),
                    value: $totalWaterLimitMl,
                    range: 1...maxSupportedWaterLimitMl,
                    step: 5,
                    format: .integer(unit: "ml"),
                    accent: theme.water,
                    accessibilityId: "custom_curve_max_water"
                )
            }

            if mode != .pressureLegacy {
                if mode == .flow {
                    HoyiHairlineDivider()
                    Toggle(isOn: $firstSegmentFlowMode) {
                        Text(strings.bi("首段使用流速控制", "Stage 1 Flow Control"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                    }
                    .frame(minHeight: 48)
                    .tint(theme.switchOn)
                    .onChange(of: firstSegmentFlowMode) { _, isFlow in
                        guard !stages.isEmpty else { return }
                        if isFlow {
                            stages[0].target = min(max(stages[0].target, 10), 100)
                        } else {
                            stages[0].target = min(max(stages[0].target, 5), 100)
                        }
                    }
                }

                HoyiHairlineDivider()
                Toggle(isOn: $pressureLogic) {
                    Text(strings.bi("启用压力跟踪", "Pressure Tracking"))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                }
                .frame(minHeight: 48)
                .tint(theme.switchOn)

                HoyiHairlineDivider()
                HoyiNumericStepperRow(
                    title: strings.bi("预浸泡时长", "Preinfusion"),
                    value: $preinfusionSeconds,
                    range: 0...127,
                    step: 1,
                    format: .integer(unit: "s"),
                    accent: theme.flow,
                    accessibilityId: "custom_curve_preinfusion"
                )

                HoyiHairlineDivider()
                HoyiNumericStepperRow(
                    title: strings.bi("首段时长上限", "Stage 1 Duration"),
                    value: $firstDurationSeconds,
                    range: 0...254,
                    step: 1,
                    format: .integer(unit: "s"),
                    accent: theme.flow,
                    accessibilityId: "custom_curve_first_duration"
                )

                HoyiHairlineDivider()
                HoyiNumericStepperRow(
                    title: strings.bi("停秤补偿", "Scale Compensation"),
                    value: $compensationTenthsG,
                    range: -1000...1000,
                    step: 1,
                    format: .tenths(unit: "g", signed: true),
                    accent: theme.weight,
                    accessibilityId: "custom_curve_compensation"
                )
            }
        }
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            if isEmbeddedStepEditor || customSaveAction != nil {
                Button {
                    Task { await saveCurve(activateAfterSave: false) }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving {
                            ProgressView().tint(theme.onPrimary)
                        }
                        Text(isEmbeddedStepEditor
                            ? strings.bi("应用到步骤", "Apply to Step")
                            : AdvancedCurveEditorCopyPolicy.saveButtonLabel(isCreating: original == nil, language: store.language))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(!validationIssues.isEmpty || isSaving)
                .accessibilityIdentifier("custom_curve_save_button")
            } else {
                HStack(spacing: 10) {
                    Button {
                        Task { await saveCurve(activateAfterSave: false) }
                    } label: {
                        HStack(spacing: 6) {
                            if isSaving {
                                ProgressView().controlSize(.small)
                            }
                            Text(AdvancedCurveEditorCopyPolicy.saveButtonLabel(isCreating: original == nil, language: store.language))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiTinted(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(!validationIssues.isEmpty || isSaving)
                    .accessibilityIdentifier("custom_curve_save_button")

                    Button {
                        Task { await saveCurve(activateAfterSave: true) }
                    } label: {
                        HStack(spacing: 6) {
                            if isSaving {
                                ProgressView().tint(theme.onPrimary)
                            }
                            Text(AdvancedCurveEditorCopyPolicy.saveAndUseButtonLabel(language: store.language))
                                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                                .lineLimit(1)
                                .minimumScaleFactor(0.86)
                        }
                        .frame(maxWidth: .infinity)
                        .hoyiPrimaryTouchTarget()
                    }
                    .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                    .disabled(!validationIssues.isEmpty || isSaving)
                    .accessibilityIdentifier("custom_curve_save_and_use_button")
                }
            }

            if !isEmbeddedStepEditor, customSaveAction == nil, original != nil {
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

    private func legendChip(label: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
                .hoyiTypography(.caption, weightOverride: 500, singleLine: true)
                .foregroundStyle(theme.ink)
        }
    }

    // MARK: - Interactive Sparkline Selection & Semantic Sync

    private func handleSparklineStageTap(_ index: Int, scrollProxy: ScrollViewProxy) {
        guard stages.indices.contains(index) else { return }
        selectedStageIndex = index
        stepperHapticTrigger &+= 1

        let targetAnchor: String
        switch editorExperience {
        case .professional:
            targetAnchor = "curve_pro_stage_\(index)"
        case .semantic:
            let section = CurveSemanticProfile.semanticSection(
                forStageIndex: index,
                stageCount: stages.count
            )
            targetAnchor = CurveSemanticEditorSection.scrollAnchor(for: section)
        }
        withAnimation(HoyiMotion.quickFade) {
            scrollProxy.scrollTo(targetAnchor, anchor: .center)
        }
    }

    private func clampSelectedStageIndex() {
        guard let idx = selectedStageIndex else { return }
        if stages.isEmpty {
            selectedStageIndex = nil
        } else if idx >= stages.count {
            selectedStageIndex = stages.count - 1
        }
    }

    /// Re-extracts semantic parameters from the current canonical document WITHOUT overwriting
    /// any underlying 4-stage values or advanced hardware flags.
    private func syncSemanticFromCanonicalDocument() {
        let extracted = CurveSemanticProfile.extract(from: candidateDocument)
        semanticExtraction = extracted
        semanticParameters = extracted.parameters
        semanticHasUserEdited = false
    }

    private func applySemanticStyleSelection(_ style: CurveSemanticStyle) {
        stepperHapticTrigger &+= 1
        var next = style.defaultParameters
        // Preserve active brew-ratio linkage if user already turned it on.
        if let dose = semanticParameters.doseTenthsG,
           let ratio = semanticParameters.brewRatioTenths {
            next = next.applyingBrewRatio(doseTenthsG: dose, ratioTenths: ratio)
        }
        if isUsingDefaultStyleName(name) {
            name = style.defaultCurveName(zh: store.language == .chinese)
            category = style.defaultCategory
        }
        applySemanticParameters(next)
    }

    private func applySemanticParameters(_ updated: CurveSemanticParameters) {
        let clamped = updated.clamped()
        semanticParameters = clamped
        semanticHasUserEdited = true

        let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? clamped.style.defaultCurveName(zh: store.language == .chinese)
            : name
        let compiled = CurveSemanticProfile.compile(
            clamped,
            id: curveId,
            name: resolvedName,
            category: category.isEmpty ? nil : category,
            compensationHundredthsGram: compensationTenthsG * 10
        )
        applyCompiledDocumentToCanonicalFields(compiled)
        semanticExtraction = CurveSemanticProfile.extract(from: compiled)
        clampSelectedStageIndex()
    }

    private func applyCompiledDocumentToCanonicalFields(_ doc: CustomCurveDocument) {
        mode = doc.controlMode == .flow ? .flow : .pressureAdvanced
        temperatureC = doc.temperatureC
        targetWeightTenthsG = doc.targetHundredthsGram / 10
        useExplicitWaterLimit = doc.totalWaterLimitMl != nil
        totalWaterLimitMl = doc.totalWaterLimitMl ?? max(1, doc.assignedWaterTenthsMl / 10)
        pressureLogic = doc.configuration?.pressureLogic ?? false
        firstSegmentFlowMode = doc.configuration?.firstSegmentFlowMode ?? (doc.controlMode == .flow)
        preinfusionSeconds = doc.configuration?.preinfusionSeconds ?? 0
        firstDurationSeconds = doc.configuration?.firstDurationSeconds ?? 0
        compensationTenthsG = (doc.configuration?.compensationHundredthsGram ?? 0) / 10
        stages = doc.stages.map {
            EditableStage(target: $0.target, waterMl: $0.waterTenthsMl / 10)
        }
    }

    private func isUsingDefaultStyleName(_ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "Custom Flow" {
            return true
        }
        return CurveSemanticStyle.allCases.contains { style in
            trimmed == style.defaultCurveName(zh: true) || trimmed == style.defaultCurveName(zh: false)
        }
    }

    // MARK: - HOYI.AI Actions

    private func triggerAiBeanRecommendation() {
        stepperHapticTrigger &+= 1
        guard store.isAiReadyForCurveHandoff else {
            withAnimation(HoyiMotion.quickFade) {
                showAiUnconfiguredNotice = true
            }
            return
        }
        showAiUnconfiguredNotice = false
        if !store.handoffBeanCurveRecommendationToAi(
            currentCurveName: name,
            fromPresentedEditor: true
        ) {
            dismiss()
        }
    }

    private func triggerAiDraftReview() {
        stepperHapticTrigger &+= 1
        guard store.isAiReadyForCurveHandoff else {
            withAnimation(HoyiMotion.quickFade) {
                showAiUnconfiguredNotice = true
            }
            return
        }
        showAiUnconfiguredNotice = false
        let doc = candidateDocument
        let extraction = CurveSemanticProfile.extract(from: doc)
        if !store.handoffCurveDraftReviewToAi(
            document: doc,
            semantic: extraction,
            fromPresentedEditor: true
        ) {
            dismiss()
        }
    }

    // MARK: - Pro Mode & Persistence Actions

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

    private func saveCurve(activateAfterSave: Bool) async {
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
            if let customSaveAction {
                let saved = try await customSaveAction(doc)
                onSaved?(saved)
                dismiss()
            } else {
                let saved = try await store.selectAndSaveCustomCurve(
                    doc,
                    expected: original,
                    activateAfterSave: activateAfterSave
                )
                onSaved?(saved)
                dismiss()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func localizedCategory(_ raw: String) -> String {
        switch raw {
        case "深烘": return HoyiV010Strings.string("curve_category_dark", language: store.language)
        case "中烘": return HoyiV010Strings.string("curve_category_medium", language: store.language)
        case "浅烘": return HoyiV010Strings.string("curve_category_light", language: store.language)
        case "超萃": return HoyiV010Strings.string("curve_category_super", language: store.language)
        default: return raw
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
