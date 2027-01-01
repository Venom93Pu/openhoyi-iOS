import HoyiData
import HoyiPresentation
import HoyiProtocol
import SwiftUI

/// Non-recursive modal sheet host coordinating seamless in-memory switching between
/// Traditional (`CustomCurveEditorView`, Schema 1–3, 1–4 stages) and Advanced
/// (`AdvancedCurveEditorView`, Schema 4, 1–20 stages) without sheet dismissal flicker
/// or SwiftUI recursive generic view types.
struct CurveEditorSheetHost: View {
    @Bindable var store: AppShellStore
    let original: CustomCurveDocument?
    let prefill: CustomCurveDocument?
    var preservePrefillId: Bool = false
    var startInAdvancedMode: Bool = false
    var aiDraftBanner: String? = nil
    var customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil
    var onSaved: ((CustomCurveDocument) -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @State private var isAdvancedMode: Bool
    @State private var workingDocument: CustomCurveDocument?
    @State private var modeSwitchNonce: Int = 0

    init(
        store: AppShellStore,
        original: CustomCurveDocument?,
        prefill: CustomCurveDocument? = nil,
        preservePrefillId: Bool = false,
        startInAdvancedMode: Bool = false,
        aiDraftBanner: String? = nil,
        customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil,
        onSaved: ((CustomCurveDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.prefill = prefill
        self.preservePrefillId = preservePrefillId
        self.startInAdvancedMode = startInAdvancedMode
        self.aiDraftBanner = aiDraftBanner
        self.customSaveAction = customSaveAction
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        let initialAdvanced = startInAdvancedMode
            || prefill?.isAdvancedMode == true
            || original?.isAdvancedMode == true
        _isAdvancedMode = State(initialValue: initialAdvanced)
        _workingDocument = State(initialValue: prefill)
    }

    var body: some View {
        Group {
            if isAdvancedMode {
                AdvancedCurveEditorView(
                    store: store,
                    original: original,
                    prefill: workingDocument ?? prefill,
                    preservePrefillId: preservePrefillId || workingDocument != nil,
                    aiDraftBanner: aiDraftBanner,
                    allowSwitchToTraditional: !(original?.isAdvancedMode == true && customSaveAction != nil),
                    customSaveAction: customSaveAction,
                    onSwitchToTraditional: { traditionalDoc in
                        workingDocument = traditionalDoc
                        isAdvancedMode = false
                        modeSwitchNonce &+= 1
                    },
                    onSaved: onSaved,
                    onDeleted: onDeleted
                )
                .id("curve_editor_advanced_\(modeSwitchNonce)")
            } else {
                CustomCurveEditorView(
                    store: store,
                    original: original,
                    prefill: workingDocument ?? prefill,
                    preservePrefillId: preservePrefillId || workingDocument != nil,
                    isEmbeddedStepEditor: false,
                    aiDraftBanner: aiDraftBanner,
                    customSaveAction: customSaveAction,
                    onSwitchToAdvanced: { advancedDoc in
                        workingDocument = advancedDoc
                        isAdvancedMode = true
                        modeSwitchNonce &+= 1
                    },
                    onSaved: onSaved,
                    onDeleted: onDeleted
                )
                .id("curve_editor_traditional_\(modeSwitchNonce)")
            }
        }
        .hoyiTypeBoundary()
    }
}

/// Editable Schema 4 Advanced Curve (1–20 stages, per-stage constant/follow pressure, flow, or bloom,
/// weight/time/water stage cuts, auto-computed safety guardrails with collapsible overrides).
///
/// Adaptive dual-device layout:
/// - iPad / wide landscape (`width >= 820 && height >= 460`): dual-column split pane with live interactive
///   `CurveStageSparklineView` + horizontal 1–20 stage capsule strip on the left and focused single-stage
///   editor on the right.
/// - iPhone portrait / compact screens: smooth single-hand vertical flow with auto-scrolling stage strip.
///
/// Every static section boundary is wrapped with `.hoyiTypeBoundary()` to keep Release `arm64` stack depth
/// well under the 1 MB limit, and every numeric input uses `HoyiNumericStepperRow` (`>= 48x48pt`).
struct AdvancedCurveEditorView: View {
    private struct EditableStage: Identifiable, Equatable {
        let id: UUID
        var name: String
        var action: AdvancedCurveProfile.StageAction
        var targetTenths: Int
        var exitType: AdvancedCurveProfile.ExitConditionType
        var exitValue: Int
        var safetyTimeoutSeconds: Int?
        var safetyWaterMl: Int?

        init(id: UUID = UUID(), stage: AdvancedCurveProfile.Stage) {
            self.id = id
            self.name = stage.name
            self.action = stage.action
            self.targetTenths = stage.targetTenths
            self.exitType = stage.exitType
            self.exitValue = stage.exitValue
            self.safetyTimeoutSeconds = stage.safetyTimeoutSeconds
            self.safetyWaterMl = stage.safetyWaterMl
        }

        var protocolStage: AdvancedCurveProfile.Stage {
            AdvancedCurveProfile.Stage(
                name: name,
                action: action,
                targetTenths: targetTenths,
                exitType: exitType,
                exitValue: exitValue,
                safetyTimeoutSeconds: safetyTimeoutSeconds,
                safetyWaterMl: safetyWaterMl
            )
        }
    }

    @Bindable var store: AppShellStore
    let original: CustomCurveDocument?
    var aiDraftBanner: String? = nil
    var allowSwitchToTraditional: Bool = true
    var customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil
    var onSwitchToTraditional: ((CustomCurveDocument) -> Void)? = nil
    var onSaved: ((CustomCurveDocument) -> Void)? = nil
    var onDeleted: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.hoyiTheme) private var theme
    @Environment(\.hoyiStrings) private var strings

    @State private var curveId: String
    @State private var isBuiltInPreset: Bool
    @State private var name: String
    @State private var category: String
    @State private var temperatureC: Int
    @State private var compensationTenthsG: Int
    @State private var stages: [EditableStage]
    @State private var selectedStageIndex: Int = 0
    @State private var safetyGuardExpanded: Bool = false

    @State private var pendingDowngradeCheck: AdvancedCurveMapper.DowngradeCheck?
    @State private var showDowngradeDialog: Bool = false
    @State private var confirmDelete: Bool = false
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var hapticTrigger: Int = 0

    private let categoryOptions: [String] = ["", "深烘", "中烘", "浅烘", "超萃"]

    init(
        store: AppShellStore,
        original: CustomCurveDocument?,
        prefill: CustomCurveDocument? = nil,
        preservePrefillId: Bool = false,
        aiDraftBanner: String? = nil,
        allowSwitchToTraditional: Bool = true,
        customSaveAction: ((CustomCurveDocument) async throws -> CustomCurveDocument)? = nil,
        onSwitchToTraditional: ((CustomCurveDocument) -> Void)? = nil,
        onSaved: ((CustomCurveDocument) -> Void)? = nil,
        onDeleted: (() -> Void)? = nil
    ) {
        self.store = store
        self.original = original
        self.aiDraftBanner = aiDraftBanner
        self.allowSwitchToTraditional = allowSwitchToTraditional
        self.customSaveAction = customSaveAction
        self.onSwitchToTraditional = onSwitchToTraditional
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        let seedDoc = prefill ?? original
        let resolvedId: String
        if let seedDoc, seedDoc.isBuiltInPreset {
            resolvedId = seedDoc.id
        } else {
            resolvedId = (preservePrefillId ? prefill?.id : nil) ?? original?.id ?? CustomCurveDocument.newId()
        }

        let resolvedProfile: AdvancedCurveProfile
        if let adv = seedDoc?.advancedProfile {
            resolvedProfile = adv
        } else if let seedDoc, let upgraded = try? AdvancedCurveMapper.fromTraditional(seedDoc) {
            resolvedProfile = upgraded
        } else {
            resolvedProfile = Self.defaultProfile(localeIsZh: store.language == .chinese)
        }

        let defaultName = store.language == .chinese ? "自定义高级曲线" : "Custom Advanced Profile"
        _curveId = State(initialValue: resolvedId)
        _isBuiltInPreset = State(initialValue: seedDoc?.isBuiltInPreset == true && customSaveAction == nil)
        _name = State(initialValue: seedDoc?.name ?? defaultName)
        _category = State(initialValue: seedDoc?.category ?? "中烘")
        _temperatureC = State(initialValue: min(max(seedDoc?.temperatureC ?? 93, 75), 105))
        _compensationTenthsG = State(initialValue: min(max(resolvedProfile.compensationHundredthsGram / 10, -1000), 1000))
        _stages = State(initialValue: resolvedProfile.stages.map { EditableStage(stage: $0) })
    }

    private static func defaultProfile(localeIsZh: Bool) -> AdvancedCurveProfile {
        AdvancedCurveProfile(
            stages: [
                AdvancedCurveProfile.Stage(
                    name: localeIsZh ? "预浸" : "Preinfuse",
                    action: .pressureConstant,
                    targetTenths: 20,
                    exitType: .weight,
                    exitValue: 150
                ),
                AdvancedCurveProfile.Stage(
                    name: localeIsZh ? "主萃" : "Main",
                    action: .pressureConstant,
                    targetTenths: 90,
                    exitType: .weight,
                    exitValue: 2600
                ),
                AdvancedCurveProfile.Stage(
                    name: localeIsZh ? "收尾" : "Finish",
                    action: .flow,
                    targetTenths: 16,
                    exitType: .weight,
                    exitValue: 3600
                ),
            ],
            compensationHundredthsGram: 0
        )
    }

    private var isPhotoWallpaper: Bool {
        store.pageBackgroundConfig.isPhoto
    }

    private var safeSelectedIndex: Int {
        min(max(selectedStageIndex, 0), max(stages.count - 1, 0))
    }

    private var currentProfile: AdvancedCurveProfile {
        AdvancedCurveProfile(
            stages: stages.map(\.protocolStage),
            compensationHundredthsGram: compensationTenthsG * 10
        )
    }

    private var candidateDocument: CustomCurveDocument {
        let profile = currentProfile
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? " " : trimmedName
        let resolvedCategory: String? = category.isEmpty ? nil : category
        let controlMode: CustomCurveDocument.ControlMode = (profile.hasFlow && !profile.hasPressure) ? .flow : .pressure
        return CustomCurveDocument(
            id: curveId,
            name: resolvedName,
            temperatureC: temperatureC,
            targetHundredthsGram: profile.finalTargetWeightHundredthsGram,
            controlMode: controlMode,
            stages: profile.legacySummaryStages(),
            totalWaterLimitMl: profile.totalSafetyWaterBudgetMl,
            configuration: nil,
            category: resolvedCategory,
            advancedProfile: profile
        )
    }

    private var validationIssues: [String] {
        if isBuiltInPreset { return [] }
        var issues: [String] = []
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(strings.bi("请输入曲线名称", "Curve name is required"))
        }
        let doc = candidateDocument
        do {
            try doc.validate()
        } catch {
            issues.append(error.localizedDescription)
        }
        if let profile = doc.advancedProfile {
            let finalWeight = profile.finalTargetWeightHundredthsGram
            if finalWeight > 0 && profile.compensationHundredthsGram >= finalWeight {
                issues.append(strings.bi(
                    "液重补偿必须小于末段目标液重",
                    "Weight offset must be less than the final stage target weight"
                ))
            }
            if let stage0 = try? profile.buildStageParameters(
                stageIndex: 0,
                temperatureC: doc.temperatureC,
                remainingSafetyWaterMl: profile.totalSafetyWaterBudgetMl
            ) {
                if !HotSwitchFramePolicy.permits(stage0) {
                    issues.append(strings.bi(
                        "首段参数未通过热切安全校验，请检查目标值与安全水量。",
                        "Stage 1 parameters are outside hot-switch safety limits."
                    ))
                }
            } else {
                issues.append(strings.bi(
                    "阶段参数超出允许范围，请核对各段目标与切段条件。",
                    "Stage parameters are outside valid limits."
                ))
            }
        }
        return Array(Set(issues)).sorted()
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let isWideSplit = proxy.size.width >= 820 && proxy.size.height >= 460
                if isWideSplit {
                    splitLayoutContent(totalWidth: proxy.size.width)
                } else {
                    compactSingleColumnContent
                }
            }
            .hoyiTypeBoundary()
            .background(theme.page)
            .hoyiHaptic(.selection, trigger: hapticTrigger)
            .navigationTitle(
                isBuiltInPreset
                    ? strings.bi("内置高级模板预览", "Advanced Template Preview")
                    : HoyiV010Strings.string("curve_advanced_editor_title", language: store.language)
            )
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(strings.bi("关闭", "Close")) {
                        dismiss()
                    }
                    .hoyiTouchTarget()
                }
                if !isBuiltInPreset && allowSwitchToTraditional {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            requestSwitchToTraditional()
                        } label: {
                            Text(strings.bi("传统模式", "Classic"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        }
                        .hoyiTouchTarget()
                        .accessibilityIdentifier("advanced_curve_switch_to_traditional_button")
                    }
                }
            }
            .alert(
                strings.bi("切换为传统曲线将简化以下特性", "Switching to Classic Will Simplify"),
                isPresented: $showDowngradeDialog
            ) {
                Button(strings.bi("简化并切换", "Simplify & Switch"), role: .destructive) {
                    performDowngradeToTraditional()
                }
                Button(strings.bi("留在高级模式", "Stay in Advanced"), role: .cancel) {
                    pendingDowngradeCheck = nil
                }
            } message: {
                Text(downgradeReasonsMessage)
            }
            .confirmationDialog(
                strings.bi("确认归档此高级曲线？", "Archive this advanced curve?"),
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button(strings.bi("删除（6秒内可撤销）", "Delete (6s Undo)"), role: .destructive) {
                    Task { await deleteCurve() }
                }
                Button(strings.bi("取消", "Cancel"), role: .cancel) {}
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("advanced_curve_editor_root")
    }

    // MARK: - Dual-Device Adaptive Layouts

    private func splitLayoutContent(totalWidth: CGFloat) -> some View {
        let leftWidth = min(max(totalWidth * 0.43, 340), 460)
        return HStack(alignment: .top, spacing: 16) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let aiDraftBanner {
                        aiDraftBannerCard(aiDraftBanner).hoyiTypeBoundary()
                    }
                    if isBuiltInPreset {
                        readOnlyPresetCard.hoyiTypeBoundary()
                    }
                    previewCard.hoyiTypeBoundary()
                    stageCapsuleStripCard.hoyiTypeBoundary()
                    basicsCard.hoyiTypeBoundary()
                }
                .padding(.vertical, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.leading, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(width: leftWidth)
            .hoyiTypeBoundary()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !validationIssues.isEmpty {
                        validationBanner(issues: validationIssues).hoyiTypeBoundary()
                    }
                    if let errorMessage {
                        inlineErrorBanner(errorMessage).hoyiTypeBoundary()
                    }
                    focusedStageEditorCard.hoyiTypeBoundary()
                    appOnlyNoticeCard.hoyiTypeBoundary()
                    actionBar.hoyiTypeBoundary()
                }
                .padding(.vertical, CGFloat(HoyiDesignMetrics.cardPaddingPt))
                .padding(.trailing, CGFloat(HoyiDesignMetrics.cardPaddingPt))
            }
            .scrollDismissesKeyboard(.interactively)
            .frame(maxWidth: .infinity)
            .hoyiTypeBoundary()
        }
    }

    private var compactSingleColumnContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let aiDraftBanner {
                    aiDraftBannerCard(aiDraftBanner).hoyiTypeBoundary()
                }
                if isBuiltInPreset {
                    readOnlyPresetCard.hoyiTypeBoundary()
                }
                previewCard.hoyiTypeBoundary()
                if !validationIssues.isEmpty {
                    validationBanner(issues: validationIssues).hoyiTypeBoundary()
                }
                if let errorMessage {
                    inlineErrorBanner(errorMessage).hoyiTypeBoundary()
                }
                stageCapsuleStripCard.hoyiTypeBoundary()
                focusedStageEditorCard.hoyiTypeBoundary()
                basicsCard.hoyiTypeBoundary()
                appOnlyNoticeCard.hoyiTypeBoundary()
                actionBar.hoyiTypeBoundary()
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Sections (Shallow View Trees with `.hoyiTypeBoundary()`)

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

    private var readOnlyPresetCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.primary)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(HoyiV010Strings.string("curve_badge_advanced_preset", language: store.language))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
                Text(strings.bi(
                    "内置高级模板不可直接修改。点击下方「复制为个人曲线」即可生成可编辑副本。",
                    "Built-in advanced templates are read-only. Duplicate to My Curves below to edit stages."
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

    private var previewCard: some View {
        let profile = currentProfile
        let stageCountText = profile.stages.count == 1
            ? HoyiV010Strings.string("curve_stage_single", language: store.language)
            : HoyiV010Strings.format("curve_stage_count_format", language: store.language, profile.stages.count)

        return HoyiGroupedSection(
            title: strings.bi("高级曲线预览", "Advanced Profile Preview"),
            photoWallpaper: isPhotoWallpaper
        ) {
            HStack(spacing: 8) {
                Text(CurveLibraryFilterPolicy.controlModeLabel(for: profile, language: store.language))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.pressure)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule(style: .continuous).fill(theme.pressure.opacity(theme.isDark ? 0.22 : 0.12)))

                if profile.requiresScale {
                    Text(HoyiV010Strings.string("curve_advanced_requires_scale", language: store.language))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.weight)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(theme.weight.opacity(theme.isDark ? 0.22 : 0.12)))
                }

                Spacer(minLength: 4)

                Text(validationIssues.isEmpty ? strings.bi("校验通过", "Valid") : strings.bi("待修正", "Needs Fix"))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(validationIssues.isEmpty ? theme.success : theme.alarm)
            }

            CurveStageSparklineView(
                profile: profile,
                showAxes: true,
                showAreaFill: true,
                selectedStageIndex: safeSelectedIndex,
                onSelectStage: { tapped in
                    guard stages.indices.contains(tapped) else { return }
                    selectedStageIndex = tapped
                    hapticTrigger &+= 1
                }
            )
            .frame(maxWidth: .infinity)
            .frame(height: 164)
            .padding(10)
            .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)

            HStack(spacing: 8) {
                Text(verbatim: "\(temperatureC)°C · \(stageCountText)")
                    .hoyiNumericReadout(.caption, weightOverride: 550, rounded: false)
                    .foregroundStyle(theme.ink)
                Spacer(minLength: 4)
                Text(HoyiV010Strings.format("curve_advanced_safety_water_budget", language: store.language, profile.totalSafetyWaterBudgetMl))
                    .hoyiNumericReadout(.caption, weightOverride: 500, rounded: false)
                    .foregroundStyle(theme.muted)
            }
        }
    }

    private var stageCapsuleStripCard: some View {
        HoyiGroupedSection(
            title: strings.bi("阶段轨道 (\(stages.count)/\(AdvancedCurveProfile.maxStages))", "Stages (\(stages.count)/\(AdvancedCurveProfile.maxStages))"),
            photoWallpaper: isPhotoWallpaper
        ) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(stages.enumerated()), id: \.element.id) { idx, st in
                            let isSelected = idx == safeSelectedIndex
                            let tint = stageAccentColor(for: st.action)
                            Button {
                                selectedStageIndex = idx
                                hapticTrigger &+= 1
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 4) {
                                        Text(verbatim: "#\(idx + 1)")
                                            .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                            .foregroundStyle(isSelected ? theme.onPrimary : tint)
                                        Text(shortStageTitle(st, index: idx))
                                            .hoyiTypography(.caption, weightOverride: isSelected ? 700 : 550, singleLine: true)
                                            .foregroundStyle(isSelected ? theme.onPrimary : theme.ink)
                                            .lineLimit(1)
                                    }
                                    Text(verbatim: stagePillMetrics(st))
                                        .hoyiTypography(.navBottomLabel, weightOverride: 500, singleLine: true)
                                        .foregroundStyle(isSelected ? theme.onPrimary.opacity(0.88) : theme.muted)
                                        .monospacedDigit()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .frame(minWidth: 74, minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
                                .background(
                                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                        .fill(isSelected ? tint : theme.innerCellFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: theme.innerCellRadius, style: .continuous)
                                        .strokeBorder(isSelected ? tint : theme.cardBorderStroke, lineWidth: isSelected ? 1.5 : 0.7)
                                )
                            }
                            .buttonStyle(.plain)
                            .id("stage_pill_\(idx)")
                            .accessibilityIdentifier("advanced_curve_stage_pill_\(idx)")
                        }

                        if !isBuiltInPreset && stages.count < AdvancedCurveProfile.maxStages {
                            Button {
                                addNewStage()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 13, weight: .bold))
                                    Text(HoyiV010Strings.string("curve_advanced_add_stage", language: store.language))
                                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                }
                                .padding(.horizontal, 14)
                                .hoyiTouchTarget()
                            }
                            .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                            .accessibilityIdentifier("advanced_curve_add_stage_button")
                        }
                    }
                    .padding(.vertical, 2)
                }
                .accessibilityIdentifier("advanced_curve_stage_strip")
                .onChange(of: selectedStageIndex) { _, next in
                    withAnimation(HoyiMotion.quickFade) {
                        proxy.scrollTo("stage_pill_\(next)", anchor: .center)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var focusedStageEditorCard: some View {
        if stages.indices.contains(safeSelectedIndex) {
            let idx = safeSelectedIndex
            let stage = stages[idx]
            let isFinalStage = idx + 1 == stages.count
            let profile = currentProfile

            HoyiGroupedSection(
                title: strings.bi("第 \(idx + 1) 段参数设置", "Stage \(idx + 1) Settings"),
                photoWallpaper: isPhotoWallpaper
            ) {
                // Stage navigation & management toolbar (>=48x48pt targets)
                stageManagementToolbar(index: idx)

                HoyiHairlineDivider()

                // Optional stage name (<= 40 chars)
                VStack(alignment: .leading, spacing: 4) {
                    Text(strings.bi("阶段名称（可选）", "Stage Name (Optional)"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)
                    TextField(
                        strings.bi("例如：预浸 / 主萃 / 降压 / 闷蒸", "e.g. Preinfuse / Main / Taper / Bloom"),
                        text: Binding(
                            get: { stages[idx].name },
                            set: { newValue in
                                stages[idx].name = Self.limitUTF16(newValue, maxUnits: AdvancedCurveProfile.maxStageNameLength)
                            }
                        )
                    )
                    .hoyiTypography(.body)
                    .foregroundStyle(theme.ink)
                    .disabled(isBuiltInPreset)
                    .submitLabel(.done)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                }

                HoyiHairlineDivider()

                // Control action selector (4 modes)
                VStack(alignment: .leading, spacing: 6) {
                    Text(strings.bi("控制方式", "Control Action"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)

                    actionSelectorGrid(for: idx)
                }

                // Target value stepper (hidden for bloom)
                if stage.action.isBloom {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "pause.circle.fill")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(theme.muted)
                            .padding(.top, 1)
                        Text(strings.bi(
                            "停泵闷蒸阶段不输出压力与水流，按下方设定时间结束后自动切换下一段。",
                            "Bloom pauses pump output (0 bar / 0 mL/s) and advances automatically once the hold timer finishes."
                        ))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
                } else {
                    HoyiHairlineDivider()
                    let isFlow = stage.action.isFlow
                    HoyiNumericStepperRow(
                        title: isFlow
                            ? strings.bi("目标流速", "Target Flow")
                            : (stage.action == .pressureFollow
                                ? strings.bi("跟随压力上限", "Follow Pressure")
                                : strings.bi("恒压目标", "Constant Pressure")),
                        value: Binding(
                            get: { stages[idx].targetTenths },
                            set: { newValue in
                                guard !isBuiltInPreset else { return }
                                stages[idx].targetTenths = newValue
                            }
                        ),
                        range: isFlow ? 10...100 : 10...120,
                        step: 1,
                        format: .tenths(unit: isFlow ? "ml/s" : "bar"),
                        accent: isFlow ? theme.tokens.waterFlow.color : theme.pressure,
                        accessibilityId: "advanced_stage_target"
                    )
                    .disabled(isBuiltInPreset)
                }

                HoyiHairlineDivider()

                // Exit condition selector (weight / time / water; bloom locked to time)
                VStack(alignment: .leading, spacing: 6) {
                    Text(isFinalStage
                        ? strings.bi("停止条件", "Stop Condition")
                        : strings.bi("切段条件", "Cut Condition"))
                        .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.muted)

                    exitTypeSelectorRow(for: idx, isBloom: stage.action.isBloom)
                }

                // Exit value stepper (via HoyiNumericStepperRow)
                stageExitStepper(for: idx, isFinalStage: isFinalStage, profile: profile)

                HoyiHairlineDivider()

                // Collapsible auto-computed safety timeout & safety water guardrails
                safetyGuardrailSection(for: idx, profile: profile)
            }
        }
    }

    private func stageManagementToolbar(index idx: Int) -> some View {
        HStack(spacing: 8) {
            Button {
                if idx > 0 {
                    selectedStageIndex = idx - 1
                    hapticTrigger &+= 1
                }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .disabled(idx <= 0)
            .accessibilityLabel(strings.bi("上一段", "Previous Stage"))

            Button {
                if idx + 1 < stages.count {
                    selectedStageIndex = idx + 1
                    hapticTrigger &+= 1
                }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .hoyiTouchTarget()
            }
            .buttonStyle(.hoyiSubtle(shape: .circle))
            .disabled(idx + 1 >= stages.count)
            .accessibilityLabel(strings.bi("下一段", "Next Stage"))

            Spacer(minLength: 4)

            if !isBuiltInPreset {
                Button {
                    moveStage(at: idx, offset: -1)
                } label: {
                    Image(systemName: "arrow.left.to.line")
                        .font(.system(size: 13, weight: .medium))
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(idx <= 0)
                .accessibilityLabel(strings.bi("前移本段", "Move Stage Earlier"))

                Button {
                    moveStage(at: idx, offset: 1)
                } label: {
                    Image(systemName: "arrow.right.to.line")
                        .font(.system(size: 13, weight: .medium))
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(idx + 1 >= stages.count)
                .accessibilityLabel(strings.bi("后移本段", "Move Stage Later"))

                Button {
                    duplicateSelectedStage(at: idx)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 14, weight: .medium))
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(stages.count >= AdvancedCurveProfile.maxStages)
                .accessibilityLabel(HoyiV010Strings.string("curve_advanced_duplicate_stage", language: store.language))
                .accessibilityIdentifier("advanced_curve_duplicate_stage_button")

                Button {
                    removeSelectedStage(at: idx)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .medium))
                        .hoyiTouchTarget()
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .disabled(stages.count <= 1)
                .accessibilityLabel(HoyiV010Strings.string("curve_advanced_delete_stage", language: store.language))
                .accessibilityIdentifier("advanced_curve_delete_stage_button")
            }
        }
    }

    /// Fixed 2x2 non-lazy action grid (never `LazyVGrid` so landscape notch sizing stays deterministic).
    private func actionSelectorGrid(for idx: Int) -> some View {
        let current = stages[idx].action
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                actionButton(.pressureConstant, selected: current == .pressureConstant, idx: idx)
                actionButton(.pressureFollow, selected: current == .pressureFollow, idx: idx)
            }
            HStack(spacing: 8) {
                actionButton(.flow, selected: current == .flow, idx: idx)
                actionButton(.bloom, selected: current == .bloom, idx: idx)
            }
        }
    }

    private func actionButton(_ action: AdvancedCurveProfile.StageAction, selected: Bool, idx: Int) -> some View {
        Button {
            applyActionChange(action, at: idx)
        } label: {
            Text(CurveLibraryFilterPolicy.stageActionLabel(action, language: store.language))
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                .lineLimit(1)
                .minimumScaleFactor(0.84)
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
        }
        .buttonStyle(selected ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius)) : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
        .disabled(isBuiltInPreset)
    }

    private func exitTypeSelectorRow(for idx: Int, isBloom: Bool) -> some View {
        let current = stages[idx].exitType
        return HStack(spacing: 8) {
            ForEach(AdvancedCurveProfile.ExitConditionType.allCases, id: \.self) { exitType in
                let selected = current == exitType
                let lockedOut = isBloom && exitType != .time
                Button {
                    applyExitTypeChange(exitType, at: idx)
                } label: {
                    Text(exitTypeLabel(exitType))
                        .hoyiTypography(.caption, weightOverride: selected ? 700 : 500, singleLine: true)
                        .frame(maxWidth: .infinity)
                        .hoyiTouchTarget()
                }
                .buttonStyle(selected ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius)) : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                .disabled(isBuiltInPreset || lockedOut)
            }
        }
    }

    @ViewBuilder
    private func stageExitStepper(
        for idx: Int,
        isFinalStage: Bool,
        profile: AdvancedCurveProfile
    ) -> some View {
        let stage = stages[idx]
        switch stage.exitType {
        case .weight:
            let prevHg = profile.previousWeightExitBefore(idx)
            let minTenths = min(
                max((prevHg + AdvancedCurveProfile.minWeightExitHundredthsGram) / 10, 5),
                AdvancedCurveProfile.maxWeightExitHundredthsGram / 10
            )
            let maxTenths = AdvancedCurveProfile.maxWeightExitHundredthsGram / 10
            HoyiNumericStepperRow(
                title: isFinalStage
                    ? strings.bi("停止累计液重", "Stop Cumulative Weight")
                    : strings.bi("切段累计液重", "Cut Cumulative Weight"),
                value: Binding(
                    get: { min(max(stages[idx].exitValue / 10, minTenths), maxTenths) },
                    set: { newTenths in
                        guard !isBuiltInPreset else { return }
                        stages[idx].exitValue = newTenths * 10
                        enforceMonotonicWeights()
                    }
                ),
                range: minTenths...maxTenths,
                step: 5,
                format: .tenths(unit: "g"),
                accent: theme.weight,
                accessibilityId: "advanced_stage_exit_weight"
            )
            .disabled(isBuiltInPreset)

        case .time:
            HoyiNumericStepperRow(
                title: stage.action.isBloom
                    ? strings.bi("闷蒸持续时长", "Bloom Duration")
                    : strings.bi("阶段持续时长", "Stage Duration"),
                value: Binding(
                    get: { stages[idx].exitValue },
                    set: { newSec in
                        guard !isBuiltInPreset else { return }
                        stages[idx].exitValue = newSec
                    }
                ),
                range: AdvancedCurveProfile.minTimeExitSeconds...AdvancedCurveProfile.maxTimeExitSeconds,
                step: 1,
                format: .integer(unit: "s"),
                accent: theme.flow,
                accessibilityId: "advanced_stage_exit_time"
            )
            .disabled(isBuiltInPreset)

        case .water:
            let minMl = AdvancedCurveProfile.minWaterExitTenths / 10
            let maxMl = AdvancedCurveProfile.maxWaterExitTenths / 10
            HoyiNumericStepperRow(
                title: isFinalStage
                    ? strings.bi("阶段停止水量", "Stop Stage Water")
                    : strings.bi("阶段切段水量", "Cut Stage Water"),
                value: Binding(
                    get: { min(max(stages[idx].exitValue / 10, minMl), maxMl) },
                    set: { newMl in
                        guard !isBuiltInPreset else { return }
                        stages[idx].exitValue = newMl * 10
                    }
                ),
                range: minMl...maxMl,
                step: 5,
                format: .integer(unit: "ml"),
                accent: theme.water,
                accessibilityId: "advanced_stage_exit_water"
            )
            .disabled(isBuiltInPreset)
        }
    }

    private func safetyGuardrailSection(for idx: Int, profile: AdvancedCurveProfile) -> some View {
        let stage = stages[idx]
        let effTimeout = profile.effectiveSafetyTimeoutSeconds(at: idx)
        let effWater = profile.effectiveSafetyWaterMl(at: idx)
        let hasOverride = stage.safetyTimeoutSeconds != nil || stage.safetyWaterMl != nil

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(HoyiMotion.quickFade) {
                    safetyGuardExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(hasOverride ? theme.preheatAmber : theme.muted)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(strings.bi("安全护栏", "Safety Guardrails"))
                                .hoyiTypography(.auxiliary, weightOverride: 550)
                                .foregroundStyle(theme.ink)
                            Text(hasOverride ? strings.bi("已自定义", "Custom") : strings.bi("自动计算", "Auto"))
                                .hoyiTypography(.navBottomLabel, weightOverride: 700, singleLine: true)
                                .foregroundStyle(hasOverride ? theme.preheatAmber : theme.muted)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(theme.innerCellFill))
                        }
                        Text(HoyiV010Strings.format("curve_stage_safety_guard", language: store.language, effTimeout, effWater))
                            .hoyiTypography(.caption, singleLine: true)
                            .foregroundStyle(theme.muted)
                            .monospacedDigit()
                    }
                    Spacer()
                    Image(systemName: safetyGuardExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("advanced_curve_safety_toggle")

            if safetyGuardExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    Text(strings.bi(
                        "默认按当前阶段参数自动推算兜底超时与限水，防止细粉堵粉或过量出水；如需微调可开启单段覆写。",
                        "Fallback timeout and water caps are auto-computed per stage to guard against choking or over-dispensing. Enable overrides only when needed."
                    ))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)

                    Toggle(isOn: Binding(
                        get: { stages[idx].safetyTimeoutSeconds != nil },
                        set: { enabled in
                            guard !isBuiltInPreset else { return }
                            stages[idx].safetyTimeoutSeconds = enabled ? effTimeout : nil
                        }
                    )) {
                        Text(strings.bi("自定义单段超时上限", "Override Stage Timeout"))
                            .hoyiTypography(.auxiliary, weightOverride: 500)
                            .foregroundStyle(theme.ink)
                    }
                    .frame(minHeight: 48)
                    .tint(theme.switchOn)
                    .disabled(isBuiltInPreset)

                    if stages[idx].safetyTimeoutSeconds != nil {
                        HoyiNumericStepperRow(
                            title: strings.bi("安全超时", "Safety Timeout"),
                            value: Binding(
                                get: { stages[idx].safetyTimeoutSeconds ?? effTimeout },
                                set: { stages[idx].safetyTimeoutSeconds = $0 }
                            ),
                            range: AdvancedCurveProfile.minSafetyTimeoutSeconds...AdvancedCurveProfile.maxSafetyTimeoutSeconds,
                            step: 5,
                            format: .integer(unit: "s"),
                            accent: theme.preheatAmber,
                            accessibilityId: "advanced_stage_safety_timeout"
                        )
                        .disabled(isBuiltInPreset)
                    }

                    if !stage.action.isBloom {
                        Toggle(isOn: Binding(
                            get: { stages[idx].safetyWaterMl != nil },
                            set: { enabled in
                                guard !isBuiltInPreset else { return }
                                stages[idx].safetyWaterMl = enabled ? effWater : nil
                            }
                        )) {
                            Text(strings.bi("自定义单段安全水量", "Override Stage Safety Water"))
                                .hoyiTypography(.auxiliary, weightOverride: 500)
                                .foregroundStyle(theme.ink)
                        }
                        .frame(minHeight: 48)
                        .tint(theme.switchOn)
                        .disabled(isBuiltInPreset)

                        if stages[idx].safetyWaterMl != nil {
                            HoyiNumericStepperRow(
                                title: strings.bi("安全水量", "Safety Water"),
                                value: Binding(
                                    get: { stages[idx].safetyWaterMl ?? effWater },
                                    set: { stages[idx].safetyWaterMl = $0 }
                                ),
                                range: AdvancedCurveProfile.minSafetyWaterMl...AdvancedCurveProfile.maxSafetyWaterMl,
                                step: 5,
                                format: .integer(unit: "ml"),
                                accent: theme.water,
                                accessibilityId: "advanced_stage_safety_water"
                            )
                            .disabled(isBuiltInPreset)
                        }
                    }

                    if hasOverride && !isBuiltInPreset {
                        Button {
                            stages[idx].safetyTimeoutSeconds = nil
                            stages[idx].safetyWaterMl = nil
                            hapticTrigger &+= 1
                        } label: {
                            Text(strings.bi("恢复本段自动护栏", "Reset Stage Guardrails to Auto"))
                                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                                .frame(maxWidth: .infinity)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(.hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
                    }
                }
                .padding(10)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            }
        }
    }

    private var basicsCard: some View {
        HoyiGroupedSection(
            title: strings.bi("基础与全局参数", "Profile Basics & Global Settings"),
            photoWallpaper: isPhotoWallpaper
        ) {
            TextField(strings.bi("曲线名称", "Curve Name"), text: $name)
                .hoyiTypography(.body)
                .foregroundStyle(theme.ink)
                .disabled(isBuiltInPreset)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(categoryOptions, id: \.self) { cat in
                        let selected = category == cat
                        let label = cat.isEmpty ? strings.bi("无分类", "None") : localizedCategory(cat)
                        Button {
                            guard !isBuiltInPreset else { return }
                            category = cat
                            hapticTrigger &+= 1
                        } label: {
                            Text(label)
                                .hoyiTypography(.navRailCompactLabel, weightOverride: selected ? 700 : 500)
                                .padding(.horizontal, 12)
                                .hoyiTouchTarget()
                        }
                        .buttonStyle(selected ? .hoyiPrimary(shape: .capsule) : .hoyiSubtle(shape: .capsule))
                        .disabled(isBuiltInPreset)
                    }
                }
            }

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: strings.bi("冲煮温度", "Brew Temperature"),
                value: $temperatureC,
                range: CustomCurveDocument.temperatureRange,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "advanced_curve_temperature"
            )
            .disabled(isBuiltInPreset)

            HoyiHairlineDivider()

            HoyiNumericStepperRow(
                title: strings.bi("末段液重补偿", "Final Weight Offset"),
                value: $compensationTenthsG,
                range: -1000...1000,
                step: 1,
                format: .tenths(unit: "g", signed: true),
                accent: theme.weight,
                accessibilityId: "advanced_curve_compensation"
            )
            .disabled(isBuiltInPreset)
        }
    }

    private var appOnlyNoticeCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(theme.pressure)
                .padding(.top, 2)
            Text(HoyiV010Strings.string("curve_advanced_app_only_hint", language: store.language))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
    }

    private var actionBar: some View {
        VStack(spacing: 10) {
            if isBuiltInPreset {
                Button {
                    Task { await duplicateBuiltInPreset() }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving { ProgressView().tint(theme.onPrimary) }
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 15, weight: .semibold))
                        Text(HoyiV010Strings.string("curve_advanced_copy_preset", language: store.language))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(isSaving)
                .accessibilityIdentifier("advanced_curve_duplicate_preset_button")
            } else {
                Button {
                    Task { await saveCurve() }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving { ProgressView().tint(theme.onPrimary) }
                        Text(strings.bi("保存曲线", "Save Curve"))
                            .hoyiTypography(.action, weightOverride: 700)
                    }
                    .frame(maxWidth: .infinity)
                    .hoyiPrimaryTouchTarget()
                }
                .buttonStyle(.hoyiPrimary(shape: .rounded(theme.primaryActionRadius)))
                .disabled(!validationIssues.isEmpty || isSaving)
                .accessibilityIdentifier("custom_curve_save_button")

                if customSaveAction == nil, original != nil {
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
                Text(verbatim: "• \(issue)")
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

    // MARK: - Stage Mutation Helpers (`AdvancedCurveProfile` Primitives)

    private func applyActionChange(_ action: AdvancedCurveProfile.StageAction, at idx: Int) {
        guard !isBuiltInPreset, stages.indices.contains(idx) else { return }
        hapticTrigger &+= 1
        stages[idx].action = action
        switch action {
        case .pressureConstant, .pressureFollow:
            if stages[idx].targetTenths < 10 || stages[idx].targetTenths > 120 {
                stages[idx].targetTenths = 90
            }
        case .flow:
            if stages[idx].targetTenths < 10 || stages[idx].targetTenths > 100 {
                stages[idx].targetTenths = 20
            }
        case .bloom:
            stages[idx].targetTenths = 0
            stages[idx].exitType = .time
            if !(AdvancedCurveProfile.minTimeExitSeconds...AdvancedCurveProfile.maxTimeExitSeconds).contains(stages[idx].exitValue) {
                stages[idx].exitValue = 15
            }
        }
        enforceMonotonicWeights()
    }

    private func applyExitTypeChange(_ exitType: AdvancedCurveProfile.ExitConditionType, at idx: Int) {
        guard !isBuiltInPreset, stages.indices.contains(idx) else { return }
        if stages[idx].action.isBloom && exitType != .time { return }
        hapticTrigger &+= 1
        stages[idx].exitType = exitType
        switch exitType {
        case .weight:
            let prev = currentProfile.previousWeightExitBefore(idx)
            let suggested = prev == 0 ? 1500 : min(prev + 600, AdvancedCurveProfile.maxWeightExitHundredthsGram)
            stages[idx].exitValue = suggested
            enforceMonotonicWeights()
        case .time:
            if !(AdvancedCurveProfile.minTimeExitSeconds...AdvancedCurveProfile.maxTimeExitSeconds).contains(stages[idx].exitValue) {
                stages[idx].exitValue = 15
            }
        case .water:
            if !(AdvancedCurveProfile.minWaterExitTenths...AdvancedCurveProfile.maxWaterExitTenths).contains(stages[idx].exitValue)
                || stages[idx].exitValue % 10 != 0 {
                stages[idx].exitValue = 300
            }
        }
    }

    private func addNewStage() {
        guard !isBuiltInPreset, stages.count < AdvancedCurveProfile.maxStages else { return }
        hapticTrigger &+= 1
        let last = stages.last
        let newStage: AdvancedCurveProfile.Stage
        if let last, last.exitType == .weight, last.exitValue + 500 <= AdvancedCurveProfile.maxWeightExitHundredthsGram {
            newStage = AdvancedCurveProfile.Stage(
                name: "",
                action: .pressureConstant,
                targetTenths: 60,
                exitType: .weight,
                exitValue: last.exitValue + 500
            )
        } else {
            newStage = AdvancedCurveProfile.Stage(
                name: "",
                action: .flow,
                targetTenths: 20,
                exitType: .water,
                exitValue: 300
            )
        }
        stages.append(EditableStage(stage: newStage))
        selectedStageIndex = stages.count - 1
        enforceMonotonicWeights()
    }

    private func duplicateSelectedStage(at idx: Int) {
        guard !isBuiltInPreset, stages.count < AdvancedCurveProfile.maxStages else { return }
        hapticTrigger &+= 1
        let result = currentProfile.duplicateStageAt(idx)
        stages = result.profile.stages.map { EditableStage(stage: $0) }
        selectedStageIndex = result.selectedIndex
    }

    private func removeSelectedStage(at idx: Int) {
        guard !isBuiltInPreset, stages.count > 1 else { return }
        hapticTrigger &+= 1
        let result = currentProfile.removeStageAt(idx, selectedIndex: selectedStageIndex)
        stages = result.profile.stages.map { EditableStage(stage: $0) }
        selectedStageIndex = result.selectedIndex
    }

    private func moveStage(at idx: Int, offset: Int) {
        let target = idx + offset
        guard !isBuiltInPreset, stages.indices.contains(idx), stages.indices.contains(target) else { return }
        hapticTrigger &+= 1
        stages.swapAt(idx, target)
        selectedStageIndex = target
        enforceMonotonicWeights()
    }

    private func enforceMonotonicWeights() {
        let normalized = currentProfile.withMonotonicWeights()
        guard normalized.stages.count == stages.count else { return }
        for i in stages.indices {
            stages[i].exitValue = normalized.stages[i].exitValue
        }
    }

    // MARK: - Mode Downgrade (Advanced -> Traditional)

    private func requestSwitchToTraditional() {
        let check = store.assessAdvancedDowngrade(currentProfile)
        if check.lossless {
            performDowngradeToTraditional()
        } else {
            pendingDowngradeCheck = check
            showDowngradeDialog = true
        }
    }

    private var downgradeReasonsMessage: String {
        let reasons = pendingDowngradeCheck?.reasons ?? []
        let lines = reasons.map { "• \(downgradeReasonText($0))" }
        return lines.joined(separator: "\n")
    }

    private func downgradeReasonText(_ reason: AdvancedCurveMapper.DowngradeReason) -> String {
        switch reason {
        case .tooManyStages:
            return strings.bi(
                "非闷蒸阶段超过 4 段，仅保留前 4 段。",
                "More than 4 non-bloom stages — only the first 4 will be kept."
            )
        case .mixedPressureFlow:
            return strings.bi(
                "包含压/流混搭或恒压与跟随压混用，将简化为单一控制模式。",
                "Mixed pressure/flow or constant/follow actions will simplify to one mode."
            )
        case .weightStageCuts:
            return strings.bi(
                "中间段按液重切段无法在传统模式保留，将转为安全水量切段。",
                "Intermediate weight cuts are not supported in Classic mode and will convert to water cuts."
            )
        case .midTimeStageCuts:
            return strings.bi(
                "非首段按时间切段将转换为水量切段。",
                "Non-first stage time cuts will convert to water cuts."
            )
        case .unsupportedBloomPosition:
            return strings.bi(
                "仅支持位于第 2 段的单个闷蒸阶段，其余闷蒸将被移除。",
                "Only one bloom stage in position #2 is supported; extra blooms will be removed."
            )
        case .safetyGuardOverrides:
            return strings.bi(
                "自定义单段安全超时与水量护栏将被清除。",
                "Custom per-stage safety timeout and water overrides will be cleared."
            )
        }
    }

    private func performDowngradeToTraditional() {
        errorMessage = nil
        do {
            let traditional = try AdvancedCurveMapper.toTraditionalDocument(from: candidateDocument)
            pendingDowngradeCheck = nil
            if let onSwitchToTraditional {
                onSwitchToTraditional(traditional)
            } else {
                Task {
                    isSaving = true
                    defer { isSaving = false }
                    do {
                        let converted = try await store.convertAdvancedToTraditional(candidateDocument)
                        onSaved?(converted)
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

    // MARK: - Persistence Actions

    private func saveCurve() async {
        errorMessage = nil
        let doc = candidateDocument
        isSaving = true
        defer { isSaving = false }
        do {
            if let customSaveAction {
                let saved = try await customSaveAction(doc)
                onSaved?(saved)
                dismiss()
            } else {
                let saved = try await store.saveAdvancedCurveDocument(doc, expected: original)
                onSaved?(saved)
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
            let copied = try await store.saveCustomCurveCopy(candidateDocument)
            onSaved?(copied)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func duplicateBuiltInPreset() async {
        errorMessage = nil
        isSaving = true
        defer { isSaving = false }
        do {
            let copy = try await store.duplicateAdvancedPresetToMyCurves(curveId)
            onSaved?(copy)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func deleteCurve() async {
        guard let original, !original.isBuiltInPreset else { return }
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

    // MARK: - Formatting Helpers

    private func stageAccentColor(for action: AdvancedCurveProfile.StageAction) -> Color {
        switch action {
        case .pressureConstant, .pressureFollow:
            return theme.pressure
        case .flow:
            return theme.tokens.waterFlow.color
        case .bloom:
            return theme.muted
        }
    }

    private func shortStageTitle(_ st: EditableStage, index: Int) -> String {
        let trimmed = st.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        return CurveLibraryFilterPolicy.stageActionLabel(st.action, language: store.language)
    }

    private func stagePillMetrics(_ st: EditableStage) -> String {
        let targetText: String
        switch st.action {
        case .pressureConstant:
            targetText = "\(CurveLibraryFilterPolicy.formatTenths(st.targetTenths))b"
        case .pressureFollow:
            targetText = "~\(CurveLibraryFilterPolicy.formatTenths(st.targetTenths))b"
        case .flow:
            targetText = "\(CurveLibraryFilterPolicy.formatTenths(st.targetTenths))mL/s"
        case .bloom:
            targetText = HoyiV010Strings.string("curve_mode_bloom", language: store.language)
        }
        let exitText: String
        switch st.exitType {
        case .weight:
            exitText = "\(CurveLibraryFilterPolicy.formatGramsCompact(hundredthsGram: st.exitValue))g"
        case .time:
            exitText = "\(st.exitValue)s"
        case .water:
            exitText = "\(CurveLibraryFilterPolicy.formatTenthsCompact(st.exitValue))mL"
        }
        return "\(targetText) · \(exitText)"
    }

    private func exitTypeLabel(_ type: AdvancedCurveProfile.ExitConditionType) -> String {
        switch type {
        case .weight: return strings.bi("液重 (g)", "Weight (g)")
        case .time: return strings.bi("时间 (s)", "Time (s)")
        case .water: return strings.bi("水量 (mL)", "Water (mL)")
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

    private static func limitUTF16(_ value: String, maxUnits: Int) -> String {
        guard value.utf16.count > maxUnits else { return value }
        var used = 0
        var end = value.startIndex
        for ch in value {
            let cost = ch.utf16.count
            if used + cost > maxUnits { break }
            used += cost
            end = value.index(after: end)
        }
        return String(value[..<end])
    }
}
