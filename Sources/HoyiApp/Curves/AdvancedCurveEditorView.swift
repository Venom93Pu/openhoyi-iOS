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
        .interactiveDismissDisabled(true)
    }
}

/// Compact `传统 | 高级` (`Classic | Advanced`) navigation-bar segmented switch shared by
/// `AdvancedCurveEditorView` and `CustomCurveEditorView`.
/// Visually renders a crisp `32pt` segmented pill while preserving `>= 48×48pt` hit targets
/// and existing XCUITest accessibility identifiers on the inactive switch target.
struct CurveEditorModeSegmentedCapsule: View {
    let isAdvanced: Bool
    let language: AppLanguage
    let disabled: Bool
    let traditionalAccessibilityId: String?
    let advancedAccessibilityId: String?
    let onSelectTraditional: () -> Void
    let onSelectAdvanced: () -> Void

    @Environment(\.hoyiTheme) private var theme

    var body: some View {
        let traditionalTitle = AdvancedCurveEditorCopyPolicy.modeTraditional(language: language)
        let advancedTitle = AdvancedCurveEditorCopyPolicy.modeAdvanced(language: language)

        HStack(spacing: 2) {
            segmentButton(
                title: traditionalTitle,
                selected: !isAdvanced,
                accessibilityId: traditionalAccessibilityId,
                action: {
                    guard isAdvanced else { return }
                    onSelectTraditional()
                }
            )
            segmentButton(
                title: advancedTitle,
                selected: isAdvanced,
                accessibilityId: advancedAccessibilityId,
                action: {
                    guard !isAdvanced else { return }
                    onSelectAdvanced()
                }
            )
        }
        .padding(.horizontal, 2)
        .background(
            Capsule(style: .continuous)
                .fill(theme.innerCellFill)
                .frame(height: 32)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
                .frame(height: 32)
                .allowsHitTesting(false)
        )
        .disabled(disabled)
        .opacity(disabled ? 0.55 : 1.0)
    }

    @ViewBuilder
    private func segmentButton(
        title: String,
        selected: Bool,
        accessibilityId: String?,
        action: @escaping () -> Void
    ) -> some View {
        let button = Button(action: action) {
            Text(title)
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                .foregroundStyle(selected ? theme.onPrimary : theme.muted)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 10)
                .frame(minWidth: 48, minHeight: 28)
                .background(
                    Capsule(style: .continuous)
                        .fill(selected ? theme.primary : Color.clear)
                )
                .hoyiTouchTarget(minWidth: 48, minHeight: 48)
        }
        .buttonStyle(.plain)

        if let accessibilityId {
            button.accessibilityIdentifier(accessibilityId)
        } else {
            button
        }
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
    @State private var safetyGuardExpanded: Bool
    @State private var showTemperaturePopover: Bool = false
    @State private var showAppOnlyPopover: Bool = false
    @State private var pendingTemplateSpec: AdvancedCurveCatalog.TemplateSpec? = nil
    @State private var showTemplateReplaceAlert: Bool = false

    @State private var pendingDowngradeCheck: AdvancedCurveMapper.DowngradeCheck?
    @State private var showDowngradeDialog: Bool = false
    @State private var confirmDelete: Bool = false
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?
    @State private var hapticTrigger: Int = 0

    private let categoryOptions: [String] = ["", "深烘", "中烘", "浅烘", "超萃"]
    private let quickTemperaturePresets: [Int] = [88, 90, 92, 93, 94, 96]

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
        let clampedCompTenths = min(max(resolvedProfile.compensationHundredthsGram / 10, -1000), 1000)
        let shouldExpandInitialSafety: Bool = {
            guard let firstStage = resolvedProfile.stages.first else { return false }
            return AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(
                stage: firstStage,
                isFinalStage: resolvedProfile.stages.count == 1,
                compensationHundredthsGram: clampedCompTenths * 10
            )
        }()

        _curveId = State(initialValue: resolvedId)
        _isBuiltInPreset = State(initialValue: seedDoc?.isBuiltInPreset == true && customSaveAction == nil)
        _name = State(initialValue: seedDoc?.name ?? defaultName)
        _category = State(initialValue: seedDoc?.category ?? "")
        _temperatureC = State(initialValue: min(max(seedDoc?.temperatureC ?? 93, 75), 105))
        _compensationTenthsG = State(initialValue: clampedCompTenths)
        _stages = State(initialValue: resolvedProfile.stages.map { EditableStage(stage: $0) })
        _safetyGuardExpanded = State(initialValue: shouldExpandInitialSafety)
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
                        CurveEditorModeSegmentedCapsule(
                            isAdvanced: true,
                            language: store.language,
                            disabled: isSaving,
                            traditionalAccessibilityId: "advanced_curve_switch_to_traditional_button",
                            advancedAccessibilityId: nil,
                            onSelectTraditional: {
                                requestSwitchToTraditional()
                            },
                            onSelectAdvanced: {}
                        )
                        .hoyiTypeBoundary()
                    }
                }
            }
            .onChange(of: selectedStageIndex) { _, _ in
                syncSafetyDisclosureForCurrentStage(forceCollapseIfNotRequired: false)
            }
            .onChange(of: stages.count) { _, _ in
                syncSafetyDisclosureForCurrentStage(forceCollapseIfNotRequired: false)
            }
            .onChange(of: compensationTenthsG) { _, _ in
                syncSafetyDisclosureForCurrentStage(forceCollapseIfNotRequired: false)
            }
            .alert(
                AdvancedCurveEditorCopyPolicy.templateReplaceConfirmTitle(language: store.language),
                isPresented: $showTemplateReplaceAlert
            ) {
                Button(
                    AdvancedCurveEditorCopyPolicy.templateReplaceConfirmAction(language: store.language),
                    role: .destructive
                ) {
                    if let spec = pendingTemplateSpec {
                        applyTemplatePreset(spec)
                    }
                    pendingTemplateSpec = nil
                }
                Button(strings.bi("取消", "Cancel"), role: .cancel) {
                    pendingTemplateSpec = nil
                }
            } message: {
                let templateName = pendingTemplateSpec?.name(localeIsZh: store.language == .chinese) ?? ""
                Text(AdvancedCurveEditorCopyPolicy.templateReplaceConfirmMessage(
                    templateName: templateName,
                    language: store.language
                ))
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
        .interactiveDismissDisabled(true)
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
                    quickUtilityPillStrip.hoyiTypeBoundary()
                    summaryBentoCard.hoyiTypeBoundary()
                    previewCard.hoyiTypeBoundary()
                    stageCapsuleStripCard.hoyiTypeBoundary()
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
                quickUtilityPillStrip.hoyiTypeBoundary()
                summaryBentoCard.hoyiTypeBoundary()
                previewCard.hoyiTypeBoundary()
                if !validationIssues.isEmpty {
                    validationBanner(issues: validationIssues).hoyiTypeBoundary()
                }
                if let errorMessage {
                    inlineErrorBanner(errorMessage).hoyiTypeBoundary()
                }
                stageCapsuleStripCard.hoyiTypeBoundary()
                focusedStageEditorCard.hoyiTypeBoundary()
                actionBar.hoyiTypeBoundary()
            }
            .padding(CGFloat(HoyiDesignMetrics.cardPaddingPt))
            .hoyiReadableContentWidth(enabled: true)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Secondary Quick Pill Strip (`[ 未分类 ▾ ]`, `[ 套用模板 ▾ ]`, `[ 仅 App ⓘ ]`)

    private var quickUtilityPillStrip: some View {
        let categoryTitle = category.isEmpty
            ? AdvancedCurveEditorCopyPolicy.uncategorizedLabel(language: store.language)
            : localizedCategory(category)
        let isZh = (store.language == .chinese)

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if isBuiltInPreset {
                    utilityCapsuleLabel(
                        text: categoryTitle,
                        fill: theme.innerCellFill,
                        stroke: theme.cardBorderStroke,
                        foreground: theme.muted
                    )
                } else {
                    Menu {
                        ForEach(categoryOptions, id: \.self) { cat in
                            let optionTitle = cat.isEmpty
                                ? AdvancedCurveEditorCopyPolicy.uncategorizedLabel(language: store.language)
                                : localizedCategory(cat)
                            Button {
                                category = cat
                                hapticTrigger &+= 1
                            } label: {
                                if category == cat {
                                    Label(optionTitle, systemImage: "checkmark")
                                } else {
                                    Text(optionTitle)
                                }
                            }
                        }
                    } label: {
                        utilityCapsuleLabel(
                            text: "\(categoryTitle) ▾",
                            fill: theme.surface,
                            stroke: theme.cardBorderStroke,
                            foreground: theme.ink
                        )
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .accessibilityIdentifier("advanced_curve_category_menu")

                    Menu {
                        ForEach(AdvancedCurveCatalog.templates) { spec in
                            let stageText = AdvancedCurveEditorCopyPolicy.bentoStageCountValue(count: spec.profile.stages.count)
                            Button {
                                pendingTemplateSpec = spec
                                showTemplateReplaceAlert = true
                                hapticTrigger &+= 1
                            } label: {
                                Text("\(spec.name(localeIsZh: isZh)) · \(spec.temperatureC)°C · \(stageText)")
                            }
                        }
                    } label: {
                        utilityCapsuleLabel(
                            text: AdvancedCurveEditorCopyPolicy.applyTemplateMenuLabel(language: store.language),
                            fill: theme.surface,
                            stroke: theme.cardBorderStroke,
                            foreground: theme.ink
                        )
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                    }
                    .accessibilityIdentifier("advanced_curve_apply_template_menu")
                }

                Button {
                    showAppOnlyPopover = true
                    hapticTrigger &+= 1
                } label: {
                    utilityCapsuleLabel(
                        text: AdvancedCurveEditorCopyPolicy.appOnlyBadgeWithInfo(language: store.language),
                        fill: theme.preheatAmber.opacity(theme.isDark ? 0.22 : 0.14),
                        stroke: theme.preheatAmber.opacity(theme.isDark ? 0.45 : 0.35),
                        foreground: theme.preheatAmber
                    )
                    .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("advanced_curve_app_only_pill")
                .popover(isPresented: $showAppOnlyPopover, arrowEdge: .top) {
                    appOnlyExplanationPopover
                        .hoyiTypeBoundary()
                        .presentationCompactAdaptation(.popover)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func utilityCapsuleLabel(
        text: String,
        fill: Color,
        stroke: Color,
        foreground: Color
    ) -> some View {
        Text(text)
            .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Capsule(style: .continuous).fill(fill))
            .overlay(Capsule(style: .continuous).strokeBorder(stroke, lineWidth: 0.75))
    }

    private var appOnlyExplanationPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.preheatAmber)
                Text(AdvancedCurveEditorCopyPolicy.appOnlyExplanationTitle(language: store.language))
                    .hoyiTypography(.action, weightOverride: 700)
                    .foregroundStyle(theme.ink)
            }
            Text(AdvancedCurveEditorCopyPolicy.appOnlyExplanationBody(language: store.language))
                .hoyiTypography(.auxiliary)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 320, alignment: .leading)
        .background(theme.surface)
    }

    // MARK: - 2×2 Summary Bento (Non-Lazy `VStack`/`HStack`, Inline Editable Curve Name)

    private var summaryBentoCard: some View {
        let profile = currentProfile

        return VStack(alignment: .leading, spacing: 10) {
            TextField(strings.bi("曲线名称", "Curve Name"), text: $name)
                .hoyiTypography(.body, weightOverride: 700)
                .foregroundStyle(theme.ink)
                .disabled(isBuiltInPreset)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .hoyiSurface(.inputField, photoWallpaper: isPhotoWallpaper)
                .accessibilityIdentifier("advanced_curve_name_field")

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    bentoTemperatureCell
                    bentoStatCell(
                        label: AdvancedCurveEditorCopyPolicy.bentoStageCountLabel(language: store.language),
                        value: AdvancedCurveEditorCopyPolicy.bentoStageCountValue(count: stages.count),
                        accent: theme.pressure
                    )
                }
                HStack(spacing: 8) {
                    bentoStatCell(
                        label: AdvancedCurveEditorCopyPolicy.bentoCutModeLabel(language: store.language),
                        value: AdvancedCurveEditorCopyPolicy.bentoCutModeValue(profile: profile, language: store.language),
                        accent: profile.requiresScale ? theme.weight : theme.water
                    )
                    bentoStatCell(
                        label: AdvancedCurveEditorCopyPolicy.bentoShotTargetLabel(language: store.language),
                        value: AdvancedCurveEditorCopyPolicy.bentoShotTargetValue(profile: profile, language: store.language),
                        accent: theme.weight
                    )
                }
            }

            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.muted)
                    .padding(.top, 2)
                Text(AdvancedCurveEditorCopyPolicy.bentoSingleTempHardwareNote(language: store.language))
                    .hoyiTypography(.caption)
                    .foregroundStyle(theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
    }

    private var bentoTemperatureCell: some View {
        Button {
            guard !isBuiltInPreset else { return }
            showTemperaturePopover = true
            hapticTrigger &+= 1
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(AdvancedCurveEditorCopyPolicy.bentoTemperatureLabel(language: store.language))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(theme.muted)
                    .lineLimit(1)
                Text(verbatim: isBuiltInPreset ? "\(temperatureC) °C" : "\(temperatureC) °C ▾")
                    .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.temperature)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
            .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
        }
        .buttonStyle(.plain)
        .disabled(isBuiltInPreset)
        .accessibilityIdentifier("advanced_curve_bento_temperature_button")
        .popover(isPresented: $showTemperaturePopover, arrowEdge: .top) {
            temperatureEditorPopover
                .hoyiTypeBoundary()
                .presentationCompactAdaptation(.popover)
        }
    }

    private var temperatureEditorPopover: some View {
        VStack(alignment: .leading, spacing: 12) {
            HoyiNumericStepperRow(
                title: AdvancedCurveEditorCopyPolicy.bentoTemperatureLabel(language: store.language),
                value: $temperatureC,
                range: CustomCurveDocument.temperatureRange,
                step: 1,
                format: .integer(unit: "°C"),
                accent: theme.temperature,
                accessibilityId: "advanced_curve_temperature"
            )
            .disabled(isBuiltInPreset)

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(quickTemperaturePresets.prefix(3), id: \.self) { temp in
                        quickTemperaturePresetButton(temp)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(quickTemperaturePresets.suffix(3), id: \.self) { temp in
                        quickTemperaturePresetButton(temp)
                    }
                }
            }

            Text(AdvancedCurveEditorCopyPolicy.bentoSingleTempHardwareNote(language: store.language))
                .hoyiTypography(.caption)
                .foregroundStyle(theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(minWidth: 300, maxWidth: 340, alignment: .leading)
        .background(theme.surface)
    }

    private func quickTemperaturePresetButton(_ temp: Int) -> some View {
        let selected = temperatureC == temp
        return Button {
            temperatureC = temp
            hapticTrigger &+= 1
        } label: {
            Text(verbatim: "\(temp)°C")
                .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .hoyiTouchTarget()
        }
        .buttonStyle(selected ? .hoyiPrimary(shape: .rounded(theme.innerCellRadius)) : .hoyiSubtle(shape: .rounded(theme.innerCellRadius)))
    }

    private func bentoStatCell(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                .foregroundStyle(theme.muted)
                .lineLimit(1)
            Text(verbatim: value)
                .hoyiTypography(.action, weightOverride: 700, singleLine: true)
                .foregroundStyle(accent)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.84)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .hoyiSurface(.innerCell, cornerRadius: theme.innerCellRadius, photoWallpaper: isPhotoWallpaper)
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

            VStack(alignment: .leading, spacing: 12) {
                // Stage header: `第 X / N 段` + `复制本段` / `删除本段`
                stageHeaderRow(index: idx)
                    .hoyiTypeBoundary()

                // Stage prev / next & reorder toolbar (>=48x48pt targets)
                stageNavigationToolbar(index: idx)
                    .hoyiTypeBoundary()

                HoyiHairlineDivider()

                // Optional stage name (<= 40 chars)
                stageNameFieldSection(for: idx)
                    .hoyiTypeBoundary()

                HoyiHairlineDivider()

                // Action section: `本段动作` + live meta explanation + single-row 4-option capsule
                stageActionSection(for: idx, action: stage.action)
                    .hoyiTypeBoundary()

                HoyiHairlineDivider()

                // Target value section: compact `HoyiNumericStepperRow` + lightweight range pill (NO giant dot-matrix readout!)
                stageTargetSection(for: idx, action: stage.action)
                    .hoyiTypeBoundary()

                HoyiHairlineDivider()

                // Cut / end condition section with differentiated header, 3-option capsule & context hint
                stageExitConditionSection(for: idx, stage: stage, isFinalStage: isFinalStage, profile: profile)
                    .hoyiTypeBoundary()

                HoyiHairlineDivider()

                // Single-line collapsible Safety Fallback (+ Final Weight Offset inside final-stage expansion)
                safetyFallbackSection(for: idx, isFinalStage: isFinalStage, profile: profile)
                    .hoyiTypeBoundary()
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hoyiSurface(.card, photoWallpaper: isPhotoWallpaper)
        }
    }

    private func stageNameFieldSection(for idx: Int) -> some View {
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
    }

    private func stageActionSection(for idx: Int, action: AdvancedCurveProfile.StageAction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(AdvancedCurveEditorCopyPolicy.stageActionSectionLabel(language: store.language))
                    .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                    .foregroundStyle(theme.muted)
                Spacer(minLength: 6)
                Text(AdvancedCurveEditorCopyPolicy.stageActionMetaExplanation(action, language: store.language))
                    .hoyiTypography(.caption, weightOverride: 550, singleLine: true)
                    .foregroundStyle(stageAccentColor(for: action))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }

            actionCapsuleRow(for: idx)
        }
    }

    @ViewBuilder
    private func stageTargetSection(for idx: Int, action: AdvancedCurveProfile.StageAction) -> some View {
        if action.isBloom {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(AdvancedCurveEditorCopyPolicy.targetValueLabel(for: .bloom, language: store.language))
                        .hoyiTypography(.auxiliary, weightOverride: 550, singleLine: true)
                        .foregroundStyle(theme.ink)
                    Spacer(minLength: 4)
                    targetRangeBadge(for: .bloom)
                }
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .padding(.top, 1)
                    Text(AdvancedCurveEditorCopyPolicy.bloomNoticeText(language: store.language))
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .hoyiSurface(.innerCell, photoWallpaper: isPhotoWallpaper)
            }
        } else {
            let isFlow = action.isFlow
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Spacer(minLength: 0)
                    targetRangeBadge(for: action)
                }
                HoyiNumericStepperRow(
                    title: AdvancedCurveEditorCopyPolicy.targetValueLabel(for: action, language: store.language),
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
        }
    }

    private func stageExitConditionSection(
        for idx: Int,
        stage: EditableStage,
        isFinalStage: Bool,
        profile: AdvancedCurveProfile
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(AdvancedCurveEditorCopyPolicy.exitConditionHeader(isFinalStage: isFinalStage, language: store.language))
                .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.muted)

            exitTypeSelectorRow(for: idx, isBloom: stage.action.isBloom)

            stageExitStepper(for: idx, isFinalStage: isFinalStage, profile: profile)

            if let hint = AdvancedCurveEditorCopyPolicy.exitContextHint(
                stage: stage.protocolStage,
                isFinalStage: isFinalStage,
                previousWeightExitHundredthsGram: profile.previousWeightExitBefore(idx),
                language: store.language
            ) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .padding(.top, 2)
                    Text(hint)
                        .hoyiTypography(.caption)
                        .foregroundStyle(theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func stageHeaderRow(index idx: Int) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: AdvancedCurveEditorCopyPolicy.stageHeader(index: idx, total: stages.count, language: store.language))
                .hoyiTypography(.section, weightOverride: 700, singleLine: true)
                .foregroundStyle(theme.ink)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.86)

            Spacer(minLength: 4)

            if !isBuiltInPreset {
                Button {
                    duplicateSelectedStage(at: idx)
                } label: {
                    Text(AdvancedCurveEditorCopyPolicy.duplicateStageLabel(language: store.language))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiTinted(shape: .rounded(theme.innerCellRadius)))
                .disabled(stages.count >= AdvancedCurveProfile.maxStages)
                .accessibilityIdentifier("advanced_curve_duplicate_stage_button")

                Button {
                    removeSelectedStage(at: idx)
                } label: {
                    Text(AdvancedCurveEditorCopyPolicy.deleteStageLabel(language: store.language))
                        .hoyiTypography(.caption, weightOverride: 700, singleLine: true)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.hoyiDestructive(prominent: false, shape: .rounded(theme.innerCellRadius)))
                .disabled(stages.count <= 1)
                .accessibilityIdentifier("advanced_curve_delete_stage_button")
            }
        }
    }

    private func stageNavigationToolbar(index idx: Int) -> some View {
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
            }
        }
    }

    /// Single-row 4-option capsule `[ 恒压 | 跟随 | 恒流 | 闷蒸 ]` (non-lazy `HStack`, fits cleanly on 390pt phones).
    private func actionCapsuleRow(for idx: Int) -> some View {
        let current = stages[idx].action
        let actions: [AdvancedCurveProfile.StageAction] = [.pressureConstant, .pressureFollow, .flow, .bloom]
        return HStack(spacing: 4) {
            ForEach(actions, id: \.self) { action in
                let selected = (current == action)
                Button {
                    applyActionChange(action, at: idx)
                } label: {
                    Text(AdvancedCurveEditorCopyPolicy.stageActionCapsuleTitle(action, language: store.language))
                        .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                        .foregroundStyle(selected ? theme.onPrimary : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? theme.primary : Color.clear)
                        )
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)
                .disabled(isBuiltInPreset)
            }
        }
        .padding(.horizontal, 3)
        .background(
            Capsule(style: .continuous)
                .fill(theme.innerCellFill)
                .frame(height: 44)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
                .frame(height: 44)
                .allowsHitTesting(false)
        )
    }

    private func targetRangeBadge(for action: AdvancedCurveProfile.StageAction) -> some View {
        let tint: Color = action.isFlow
            ? theme.tokens.waterFlow.color
            : (action.isBloom ? theme.muted : theme.pressure)
        return Text(verbatim: AdvancedCurveEditorCopyPolicy.targetRangePill(for: action, language: store.language))
            .hoyiTypography(.navBottomLabel, weightOverride: 550, singleLine: true)
            .foregroundStyle(tint)
            .monospacedDigit()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(theme.isDark ? 0.20 : 0.12))
            )
    }

    private func exitTypeSelectorRow(for idx: Int, isBloom: Bool) -> some View {
        let current = stages[idx].exitType
        return HStack(spacing: 4) {
            ForEach(AdvancedCurveProfile.ExitConditionType.allCases, id: \.self) { exitType in
                let selected = current == exitType
                let lockedOut = isBloom && exitType != .time
                Button {
                    applyExitTypeChange(exitType, at: idx)
                } label: {
                    Text(AdvancedCurveEditorCopyPolicy.exitTypeCapsuleLabel(exitType, language: store.language))
                        .hoyiTypography(.caption, weightOverride: selected ? 700 : 550, singleLine: true)
                        .foregroundStyle(
                            selected
                                ? theme.onPrimary
                                : (lockedOut ? theme.muted.opacity(0.45) : theme.ink)
                        )
                        .lineLimit(1)
                        .minimumScaleFactor(0.80)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background(
                            Capsule(style: .continuous)
                                .fill(selected ? theme.primary : Color.clear)
                        )
                        .hoyiTouchTarget(minWidth: 48, minHeight: 48)
                }
                .buttonStyle(.plain)
                .disabled(isBuiltInPreset || lockedOut)
            }
        }
        .padding(.horizontal, 3)
        .background(
            Capsule(style: .continuous)
                .fill(theme.innerCellFill)
                .frame(height: 44)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(theme.cardBorderStroke, lineWidth: 0.75)
                .frame(height: 44)
                .allowsHitTesting(false)
        )
    }

    @ViewBuilder
    private func stageExitStepper(
        for idx: Int,
        isFinalStage: Bool,
        profile: AdvancedCurveProfile
    ) -> some View {
        let stage = stages[idx]
        let stepperLabel = AdvancedCurveEditorCopyPolicy.exitValueStepperLabel(
            action: stage.action,
            exitType: stage.exitType,
            isFinalStage: isFinalStage,
            language: store.language
        )
        switch stage.exitType {
        case .weight:
            let prevHg = profile.previousWeightExitBefore(idx)
            let minTenths = min(
                max((prevHg + AdvancedCurveProfile.minWeightExitHundredthsGram) / 10, 5),
                AdvancedCurveProfile.maxWeightExitHundredthsGram / 10
            )
            let maxTenths = AdvancedCurveProfile.maxWeightExitHundredthsGram / 10
            HoyiNumericStepperRow(
                title: stepperLabel,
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
                title: stepperLabel,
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
                title: stepperLabel,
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

    private func safetyFallbackSection(
        for idx: Int,
        isFinalStage: Bool,
        profile: AdvancedCurveProfile
    ) -> some View {
        let stage = stages[idx]
        let effTimeout = profile.effectiveSafetyTimeoutSeconds(at: idx)
        let effWater = profile.effectiveSafetyWaterMl(at: idx)
        let hasOverride = stage.safetyTimeoutSeconds != nil || stage.safetyWaterMl != nil
        let compHg = compensationTenthsG * 10
        let hasFinalComp = isFinalStage && compHg != 0
        let summaryLine = AdvancedCurveEditorCopyPolicy.safetyFallbackSummaryLine(
            effectiveTimeoutSeconds: effTimeout,
            effectiveWaterMl: effWater,
            hasManualOverride: hasOverride,
            isFinalStage: isFinalStage,
            exitType: stage.exitType,
            compensationHundredthsGram: compHg,
            language: store.language
        )
        let displayLine = safetyGuardExpanded
            ? summaryLine.replacingOccurrences(of: "▾", with: "▴")
            : summaryLine

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(HoyiMotion.quickFade) {
                    safetyGuardExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle((hasOverride || hasFinalComp) ? theme.preheatAmber : theme.muted)
                    Text(displayLine)
                        .hoyiTypography(.caption, weightOverride: 550)
                        .foregroundStyle((hasOverride || hasFinalComp) ? theme.ink : theme.muted)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: CGFloat(HoyiFontPolicy.minTouchTargetPt))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("advanced_curve_safety_toggle")

            if safetyGuardExpanded {
                safetyFallbackExpandedBody(
                    idx: idx,
                    stage: stage,
                    effTimeout: effTimeout,
                    effWater: effWater,
                    hasOverride: hasOverride,
                    hasFinalComp: hasFinalComp,
                    isFinalStage: isFinalStage
                )
                .hoyiTypeBoundary()
            }
        }
    }

    private func safetyFallbackExpandedBody(
        idx: Int,
        stage: EditableStage,
        effTimeout: Int,
        effWater: Int,
        hasOverride: Bool,
        hasFinalComp: Bool,
        isFinalStage: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(strings.bi(
                "默认按当前阶段自动推算兜底超时与水量上限，防止细粉堵粉或过量出水；如需微调可按段覆写。",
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
                Text(AdvancedCurveEditorCopyPolicy.safetyTimeoutStepperLabel(language: store.language))
                    .hoyiTypography(.auxiliary, weightOverride: 500)
                    .foregroundStyle(theme.ink)
            }
            .frame(minHeight: 48)
            .tint(theme.switchOn)
            .disabled(isBuiltInPreset)

            if stages[idx].safetyTimeoutSeconds != nil {
                HoyiNumericStepperRow(
                    title: AdvancedCurveEditorCopyPolicy.safetyTimeoutStepperLabel(language: store.language),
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
                    Text(AdvancedCurveEditorCopyPolicy.safetyWaterStepperLabel(language: store.language))
                        .hoyiTypography(.auxiliary, weightOverride: 500)
                        .foregroundStyle(theme.ink)
                }
                .frame(minHeight: 48)
                .tint(theme.switchOn)
                .disabled(isBuiltInPreset)

                if stages[idx].safetyWaterMl != nil {
                    HoyiNumericStepperRow(
                        title: AdvancedCurveEditorCopyPolicy.safetyWaterStepperLabel(language: store.language),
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

            if isFinalStage && (stage.exitType == .weight || compensationTenthsG != 0) {
                HoyiHairlineDivider()
                HoyiNumericStepperRow(
                    title: AdvancedCurveEditorCopyPolicy.finalCompensationStepperLabel(language: store.language),
                    value: $compensationTenthsG,
                    range: -1000...1000,
                    step: 1,
                    format: .tenths(unit: "g", signed: true),
                    accent: theme.weight,
                    accessibilityId: "advanced_curve_compensation"
                )
                .disabled(isBuiltInPreset)
            }

            if (hasOverride || hasFinalComp) && !isBuiltInPreset {
                Button {
                    stages[idx].safetyTimeoutSeconds = nil
                    stages[idx].safetyWaterMl = nil
                    if isFinalStage {
                        compensationTenthsG = 0
                    }
                    hapticTrigger &+= 1
                } label: {
                    Text(AdvancedCurveEditorCopyPolicy.safetyResetAutoLabel(language: store.language))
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
            } else if customSaveAction != nil {
                Button {
                    Task { await saveCurve(activateAfterSave: false) }
                } label: {
                    HStack(spacing: 8) {
                        if isSaving { ProgressView().tint(theme.onPrimary) }
                        Text(AdvancedCurveEditorCopyPolicy.saveButtonLabel(isCreating: original == nil, language: store.language))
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
                            if isSaving { ProgressView().controlSize(.small) }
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
                            if isSaving { ProgressView().tint(theme.onPrimary) }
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

                if original != nil {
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

    private func applyTemplatePreset(_ spec: AdvancedCurveCatalog.TemplateSpec) {
        guard !isBuiltInPreset else { return }
        let isZh = (store.language == .chinese)
        let localized = AdvancedCurveCatalog.localizedProfile(for: spec, localeIsZh: isZh)
        stages = localized.stages.map { EditableStage(stage: $0) }
        temperatureC = min(max(spec.temperatureC, 75), 105)
        compensationTenthsG = min(max(localized.compensationHundredthsGram / 10, -1000), 1000)
        if category.isEmpty {
            category = spec.category
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "自定义高级曲线" || trimmed == "Custom Advanced Profile" {
            name = spec.name(localeIsZh: isZh)
        }
        selectedStageIndex = 0
        syncSafetyDisclosureForCurrentStage(forceCollapseIfNotRequired: true)
        hapticTrigger &+= 1
    }

    private func syncSafetyDisclosureForCurrentStage(forceCollapseIfNotRequired: Bool) {
        guard stages.indices.contains(safeSelectedIndex) else { return }
        let idx = safeSelectedIndex
        let shouldAutoExpand = AdvancedCurveEditorCopyPolicy.shouldAutoExpandSafetySection(
            stage: stages[idx].protocolStage,
            isFinalStage: idx + 1 == stages.count,
            compensationHundredthsGram: compensationTenthsG * 10
        )
        if shouldAutoExpand {
            safetyGuardExpanded = true
        } else if forceCollapseIfNotRequired {
            safetyGuardExpanded = false
        }
    }

    // MARK: - Persistence Actions

    private func saveCurve(activateAfterSave: Bool) async {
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
        return AdvancedCurveEditorCopyPolicy.stageActionCapsuleTitle(st.action, language: store.language)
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
            targetText = AdvancedCurveEditorCopyPolicy.stageActionCapsuleTitle(.bloom, language: store.language)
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
